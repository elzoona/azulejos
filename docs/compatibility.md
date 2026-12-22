# Rust to Swift compatibility

This is a draft for roadmap item P3. It maps every user-facing feature in the Rust [controls](../reference/rust/docs/controls.md), [configuration](../reference/rust/docs/configuration.md) and [limitations](../reference/rust/docs/limitations.md) to the Swift code or a [roadmap](roadmap.md) ID. It describes the working tree on 2026-12-22. The [open decisions](#open-decisions) need the owner's answer before any format or interface is public.

| Status | Meaning |
| --- | --- |
| Supported | Works in the preview, with the source or test named. Live behavior on real apps still needs P2. |
| Partial | Some of the behavior works. The note gives the gap, and the roadmap ID owns the rest. |
| Planned | Not in the preview. The roadmap ID covers it. |
| Deferred | A Rust Lab. D1 must accept it first. |
| Unassigned | Not in the preview, and no roadmap item covers it. See [features without a roadmap ID](#features-without-a-roadmap-id). |
| Proposed drop | Recommended to leave out of Swift. The owner has not confirmed it. |

The preview manages one app per session, on every display. Its choices are not saved between launches. "Settings" in the Rust column means the app's Settings window.

## Shortcuts and focus

Rust defaults are shown. Swift registers six fixed ⌃⌥⌘ [shortcuts](../README.md#automatic-tiling-and-shortcuts) and none of the Rust chords.

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Cycle windows | Option-backtick and Shift go through tiles, then floats, on the workspace | Partial | T2 | ⌃⌥⌘← and → cycle one app's tiles across displays. `automaticReflowsNewWindowsAndRestoresFirstFrames` |
| Focus by direction | Option+H/J/K/L, including across displays | Planned | T2 | |
| Last used window | `focus recent`, unbound, on the current workspace | Planned | T2 | Needs the last-focus model in W1 |
| Focus one window only | Sibling windows of the app stay behind on other displays | Partial | T2 | [Accessibility](../Sources/Spacegaucho/Accessibility.swift) raises one window, then [Manager](../Sources/Spacegaucho/Manager.swift) activates the app. Sibling order is untested. |
| Move or nest a tile | Option+Shift+H/J/K/L, including across displays | Planned | T2 | |
| Toggle split axis | Option+/ flips the workspace's root split | Partial | T2 | ⌃⌥⌘Space flips every display at once. `automaticRequiresConsentAndShortcutsAndStopsBeforeFirstTick` |
| Resize a tile | Option+- and Option+= change it by 50 points. The CLI also sets an exact width or height. | Planned | T2 | The planner accepts weights, but no control sets them |
| Balance a split | `balance` equalizes the immediate split | Planned | T2 | |
| Fullscreen Layout | Option+Shift+F stacks all tiles at full size without native fullscreen | Planned | T2 | |
| Float or retile | Option+Shift+Space. The state survives switches and restarts. | Planned | T2 | |
| Pin | A float that shows on every workspace of its display | Unassigned | None | U1 could store the rule, but no item covers the behavior |
| Switch or send to a workspace | Option+1 to 0 and named letters. Shift sends the window. A repeat cycles windows. | Planned | W4 | |
| Previous workspace | Option+Tab, across displays | Planned | W4 | |
| Step along workspaces | `switch next` or `prev`, and `move next` or `prev`, on one display | Planned | W4 | |
| Move window to another display | `move-display`, unbound, follows the window | Planned | T2 | Not named in T2. Closest to its reorder and navigation work. |
| Move workspace to another display | Option+Shift+Tab | Planned | W4 | |
| Send tab to workspace | `move-tab` uses the app's Move Tab to New Window menu item | Unassigned | None | |
| Rebind or unbind | `[shortcuts.bindings]` or Settings, with a recorder | Planned | U1 | |
| Base modifier | `alt` by default. Settings offers ⌥, ⌃⌥ and ⌃⌥⌘. | Planned | U1 | Swift is fixed at ⌃⌥⌘ |
| Turn off default shortcuts | `defaults = false` keeps only custom bindings | Planned | U1 | |
| Shortcut conflict | Tiling pauses with `Hotkeys unavailable` | Supported | B4 | Swift releases the set and does not start. [Shortcuts](../Sources/Spacegaucho/Shortcuts.swift), `automaticRequiresConsentAndShortcutsAndStopsBeforeFirstTick` |
| Keyboard layouts | Character keys follow the input source. Chords needed for typing are skipped. | Unassigned | None | T3 covers collisions, not input sources. Swift uses fixed, non-character key codes. |
| Secure Input | Plain Option chords pause and the holding app is named | Planned | T3 | |
| Option-click keeps the app visible | `option_click_keep_visible`, on by default | Unassigned | None | |
| Input queue | Up to 64 commands and gestures run in order while busy | Partial | T3 | Focus steps add up between passes. There is no general queue. [Manager](../Sources/Spacegaucho/Manager.swift) |

## Gestures and pointer

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Trackpad swipe | `trackpad_swipe`, on by default. A horizontal swipe steps through workspaces. | Unassigned | None | T3 names keyboard, menu and pointer actions, not trackpad gestures |
| Swipe tuning | `trackpad_swipe_fingers` (3 or 4), `trackpad_swipe_threshold` (3 to 40%) and `trackpad_swipe_suppress_scroll` | Unassigned | None | Follows the swipe decision |
| Drag a tile | Previews the landing slot, then swaps, splits or docks | Planned | T3 | |
| Resize with the pointer | Updates split weights | Planned | T3 | Swift waits for the mouse button, then restores the planned size |
| Drag a float to another display | The float joins that display's visible workspace | Planned | T3 | Depends on floats in T2 |
| Mouse follows focus | `mouse_follows_focus` is `off`, `display` or `window` | Unassigned | None | |

## Layout and window eligibility

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Automatic tiling | Tiles eligible windows of all apps | Partial | T1 | One chosen app, until it exits or you stop. `automaticReflowsNewWindowsAndRestoresFirstFrames` |
| Dwindle layout | Default. New windows split the focused tile along its longer side. | Planned | T2 | T2 depends on the layouts chosen in P3. The preview has columns and rows only. |
| Columns layout | New windows join the focused tile's split as equal siblings | Partial | T2 | Swift adds new windows at the end, not beside the focused tile. [Layout](../Sources/SpacegauchoCore/Layout.swift), `automaticReflowsNewWindowsAndRestoresFirstFrames` |
| Inner gap | 0 to 48 points, default 0 | Partial | U1 | Same range, but one value sets both gaps, defaults to 8 and is not saved. `automaticRequiresConsentAndShortcutsAndStopsBeforeFirstTick` |
| Screen-edge gaps | `outer` plus a value per edge, 0 to 128 points | Partial | U1 | The edges use the inner gap. `displaysReconnectAndTabKeepsWeightedSlot` |
| Lone-window size limit | `single_window_max_width` and `single_window_max_height` center one tile on wide displays | Unassigned | None | T2 covers minimum sizes, not this limit |
| Open new windows floating | `float_new_windows` | Planned | U1 | Depends on floats in T2 |
| Reflow on close, minimize or hide | Immediate | Supported | B4 | Swift reflows after the fourth complete observation without the window. `automaticReflowsNewWindowsAndRestoresFirstFrames` |
| Native fullscreen | The slot retires after 2 seconds and the window returns to its old position | Partial | R2 | Swift excludes fullscreen windows and does not restore the position. [Accessibility](../Sources/Spacegaucho/Accessibility.swift) |
| App refuses a size | The tile grows to its minimum and siblings shrink | Planned | T2 | Swift stops and restores the original frames |
| Native tabs | A tab change keeps the slot, order and weight. Unclear changes wait. | Supported | B2 | `ghosttyReplayPreservesSlot`, `ambiguityCanResolveBeforeExpiry` |
| Standard windows | Tiled by default | Supported | B4 | [Accessibility](../Sources/Spacegaucho/Accessibility.swift) requires a movable, resizable standard window |
| Dialogs and fixed-size windows | Float on their workspace | Planned | R2 | Swift ignores them. Floating them also needs T2. |
| Built-in floating utilities | A list of 20 bundle IDs floats by default | Planned | U1 | Depends on floats in T2 |
| Overlays, sheets and popovers | Never managed | Partial | R2 | [Accessibility](../Sources/Spacegaucho/Accessibility.swift) skips other subroles but does not check the window level |

## Workspaces

Parking and the workspace model do not exist in the preview. The modes below depend on [an open decision](#workspace-modes).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Shared mode | Default. Workspaces 1 to 5 use the main display and 6 to 10 the secondary. | Planned | W1 | |
| Separate per display | `per_display_workspaces` gives each display its own 1 to 10 | Planned | W1 | |
| One per display | `single_workspace_per_display` merges each display's workspaces and suspends routes and launch lists | Planned | W1 | The preview already lays out each display alone. W4 names this mode's navigation. |
| Named workspaces | A to Z, enabled by a rule or workspace entry | Planned | W1 | |
| Workspace order | `workspace_order` sets the listing and swipe order | Planned | W1 | |
| Display assignment | `monitor` takes `main`, `secondary`, a UUID or a name | Planned | W1 | |
| Parking and switch rollback | Shows incoming windows before hiding outgoing ones. A timeout rolls back. | Planned | W2, W3 | |
| Remember focus per workspace | Restores the last tile or float. An empty workspace can be the target. | Planned | W1 | |
| Follow external activation | The Dock or ⌘Tab switches to the window's workspace | Planned | W4 | Not named in W4. Closest to its focus checks. |
| Restore after restart | Order, splits, weights, floats and focus | Planned | W4 | W4 names focus and order only |
| Remembered placements | `window-memory.json` puts windows back after an app relaunch or reboot | Unassigned | None | T1 tests relaunch but does not restore placement. The Rust file stores titles and document paths. |
| Launch on switch | `launch` opens up to a list of apps for a workspace | Unassigned | None | |
| Ghost Slots | Reserves and draws slots while those apps start | Unassigned | None | Follows launch on switch |
| Workspace HUD | `hud`, `hud_style` and `hud_position` show icons or layouts at the top or bottom of each display | Planned | W4 | W4 covers indicators, not the HUD's styles or its app-icon menu |

## Displays and macOS Spaces

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Independent display layouts | Each display has its own tiles | Supported | B1 | `displaysReconnectAndTabKeepsWeightedSlot` |
| Unplug and reconnect | Windows fall back to the main display and return | Partial | T4 | The planner keeps home displays, choosing the best overlap instead of main. `displaysReconnectAndTabKeepsWeightedSlot` |
| Pause on the built-in display | `pause_on_builtin_display` stops tiling without an external display | Unassigned | None | |
| macOS Spaces | Assumes one Space per display. Holds changes while Spaces move and restores layouts on return. | Planned | W3 | |
| Mission Control | Holds changes while it is open. Parked windows can shrink its thumbnails. | Unassigned | None | W3 covers native Spaces but not Mission Control |

## Rules and configuration

The Rust schema is version 1 TOML and rejects unknown keys. The Swift format waits for the [import decision](#config-import).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| `float` and `tile` rules | Force a matching window to float or tile | Planned | U1 | |
| `pin` rule | Pins a matching window | Unassigned | None | Follows the pin decision |
| `ignore` rule | Never manages the window | Planned | T1, U1 | T1 covers exclusions |
| `route` rule | Sends an app's first or every new window to a workspace | Planned | U1 | |
| Rule matching | `bundle_id`, exact `title` or part of it with `title_contains`. The first match wins. | Planned | U1 | Titles must stay out of logs and saved state |
| No regex or app-space schemas | Left out on purpose | Proposed drop | None | Keep the Rust limit |
| Config file | `config.toml`, checked, with atomic edits that keep comments | Planned | U1 | |
| Live reload | Applies edits and keeps the last valid file | Planned | U1 | In Rust, a new workspace letter gets its shortcuts at the next start |
| Config paths | `SPACEGAUCHO_CONFIG` and `SPACEGAUCHO_APPLICATION_SUPPORT` | Unassigned | None | Swift tests inject a folder. The app has no override. |
| Display scope | `SPACEGAUCHO_MANAGED_DISPLAY` limits test processes | Proposed drop | None | A Rust test aid |

## App, menu and recovery

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Menu-bar item | Shows layouts, workspaces and errors. `menu_bar_icon` is `full`, `compact` or `off`. | Planned | U2 | |
| Settings window | General, Layout, Rules, Workspaces, Shortcuts, Activity and Labs panes | Partial | U2 | [Preferences](../Sources/Spacegaucho/App.swift) sets the axis and gap for this launch |
| Setup tour | Guides permission, suggests an arrangement and offers practice | Planned | U2 | U2 covers onboarding, not the suggested arrangement |
| Launch at login | Off or on, with approval status | Planned | U2 | |
| Pause and resume | Pause restores parked windows. Tiling resumes at launch. | Partial | U2 | Stop restores original frames. Each start needs new consent. `automaticReflowsNewWindowsAndRestoresFirstFrames` |
| Restore on quit | Tries for 15 seconds, then keeps unrestored entries | Supported | B3 | Swift tries once and keeps failed entries. [App](../Sources/Spacegaucho/App.swift), `restoreRetainsOnlyUnconfirmedEntriesAndSurvivesWriteFailure` |
| Recover after a crash | The next launch restores or resumes from saved frames | Partial | R3, R4 | Swift waits for you to click Restore originals. `relaunchReadsPrivateJournalAndRefusesCorruption` |
| Single running copy | `control.lock` | Supported | B3 | `simulationAndExclusiveRecovery` |
| Activity diagnostics | `journal.jsonl`, `agent.log`, `doctor`, `ctl wrong` and anomaly kinds | Partial | B9 | The Activity Log holds 200 events in memory. `activityIsBoundedAndDoesNotCopyErrorPayloads`. No item covers a saved journal or `doctor`. |
| Updates | `update_channel` is `stable` or `dev`. Installs after restoring windows | Planned | Q3 | Q3 makes automatic updates optional. Channels are not mentioned. |
| Playground | ⇧⌘D opens a preview of the Rune interface | Proposed drop | None | Specific to Rune |

## CLI and control interfaces

The preview has no user CLI, socket or URL scheme. Its `--check-accessibility` argument only serves [a script](../scripts/check-accessibility). These rows depend on [an open decision](#cli-compatibility).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Control socket | A private `control.sock` takes one-line commands up to 4 KiB | Planned | U3 | |
| `ctl` actions | Runs workspace, window, layout, pause and quit commands, plus `retile`, `switch-target` and `move-app` | Planned | U3 | Each command also needs its feature |
| `ctl status`, `debug` and `settings` | Print title-free JSON state | Planned | U3 | |
| `ctl open-*` and app commands | Open Settings or Accessibility, check for updates, toggle login or restart | Planned | U3 | |
| `config`, `rules`, `workspaces` and `config-check` | Inspect, validate and edit the config file, with `--json` | Planned | U3 | Depends on U1 |
| `displays` | Lists connected displays as JSON | Planned | U3 | |
| `hud` | Draws live state in the terminal | Proposed drop | None | `status` can serve scripts |
| `snapshot`, `retile`, `watch`, `watch-window`, `run` and `replay` | Developer probes, some with `--apply` | Proposed drop | None | Swift replays fixtures in tests. `ghosttyReplayPreservesSlot`. `--apply` would bypass the app's consent. |
| `spacegaucho://` links | Open a Settings pane, feature or Lab and change nothing | Planned | U3 | |
| Web links | `https://anoma.ly/spacegaucho/…` redirects to the app | Unassigned | None | Depends on who runs that domain and on the website cutover in Q5 |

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
| macOS version | 14 or later, not checked on clean machines | Supported | Q1 | [Package](../Package.swift) sets the minimum. Q1 tests the versions. |
| Processor | Release downloads are Apple silicon only | Planned | Q3 | The preview builds for the Mac it runs on. See [supported hardware](#supported-hardware). |
| Private window ID symbol | Needed to match windows. No SIP change. | Supported | Q1 | [Accessibility](../Sources/Spacegaucho/Accessibility.swift) stops if it is missing. Q1 adds a test. |
| Mac App Store | Not possible with private symbols | Proposed drop | None | Swift has the same limit |
| Self-moving windows | Windows that keep leaving the parking spot become `parking_exempt` | Planned | W3 | Not named in W3. Closest to its rule against stranded windows. |

## Features without a roadmap ID

Each one needs a new roadmap item, a place in an existing item or an explicit drop.

- Workspaces: remembered placements, launch on switch and Ghost Slots.
- Windows: pin (behavior and rule), send tab to workspace, and the lone-window size limit.
- Input: trackpad swipe and its tuning, keyboard layouts, mouse follows focus, and Option-click keeps the app visible.
- Displays: pause on the built-in display and Mission Control.
- Tools: config path overrides and web links.

Parts of assigned features are also uncovered: a saved journal and `doctor`, HUD styles and app-icon menu, the suggested arrangement in the setup tour, and update channels. Three rows use the closest ID, although its text does not name them: moving a window to another display (T2), following external activation (W4) and self-moving windows (W3).

## Differences in the Rust sources

These affect how the Rust documents should be read. The Rust files are unchanged.

- Controls says every shortcut can move to another base modifier. The two Scratchpad chords always use Option in [the hotkey code](../reference/rust/src/hotkeys.rs). They can be unbound, but `[shortcuts.bindings]` has no `scratchpad` command to bind elsewhere.
- Configuration says "Picking another mode" restores hidden Scratchpad windows. That wording belongs to the workspace `Mode` menu. For the Scratchpad it means turning the Lab off.
- The first paragraph on display assignments in Configuration has a broken sentence, "Setting Set Settings › Workspaces".
- Limitations lists the options that Settings lacks but leaves out `float_new_windows`, which only the file and the CLI can set.

## Open decisions

None of these is settled. Each recommendation is for the owner to accept or change.

### Workspace modes

| Option | Tradeoff |
| --- | --- |
| All three modes | Full parity, but every switch, route and unplug test runs three times |
| Shared only | Matches the Rust default and its display assignments. Users of the other two modes lose them. |
| One per display only | Needs no parking or workspace switching. There is one workspace per display. |
| Shared and One per display | Covers the default and a display-based workflow. Separate per display waits. |

**Recommendation:** ship Shared and One per display in 1.0, and defer Separate per display. One per display is close to what the planner does now, so it can work before parking is safe. Separate per display makes a number mean something different on each display, which complicates shortcuts, routes and unplugging. Store workspaces under opaque IDs so it can be added later.

**Blocks:** W1 and W4, the workspace keys in U1, and shortcut and command meanings in U3.

### Config import

| Option | Tradeoff |
| --- | --- |
| No import | Least work. Users rebuild their rules and shortcuts by hand. |
| Share the Rust file | No migration, but Rust rejects unknown keys, so any Swift-only key would make the file invalid for Rust |
| Import once on request | Keeps the formats apart. Needs a TOML reader and a mapping for each key. |

**Recommendation:** import once, on request, into a versioned file that Swift owns. This lets the Swift format change without breaking a rollback to Rust. Show a preview that lists every key Swift cannot use, and apply nothing until the user confirms. Reject an invalid file or an unknown version. Never write to the Rust file, and never import `parked-windows.json` or `workspace-state.json`. The Rust app must restore its own windows first.

**Blocks:** the file format in U1 and the migration in U4. U4 now says to reject unsupported imports, so the owner must also choose between rejecting the whole file and listing skipped keys.

### CLI compatibility

| Option | Tradeoff |
| --- | --- |
| Full `ctl` parity | Scripts keep working, but Swift must keep every command and JSON shape, including those for dropped features |
| No CLI | Smallest surface. Scripts and launchers lose control of the app. |
| Small, versioned subset | Common scripts keep working. Scripts that use other commands need changes. |

**Recommendation:** ship a small subset that keeps the Rust command words. Start with `status`, `pause`, `resume`, `quit`, `switch`, `move`, `focus`, `move-direction`, `layout`, `float` and `fullscreen`, each added when its feature lands. Give `status` a version field, and promise nothing about `debug`, `settings` or `doctor` output. This keeps the usual scripts working without freezing internal state. Until cutover, use a different command name and socket, because the Rust installer owns `~/.local/bin/spacegaucho`.

**Blocks:** U3, the names of shared commands in T3 and the command guide in Q5.

### Supported hardware

| Option | Tradeoff |
| --- | --- |
| Apple silicon only | One build to test. Intel Macs on macOS 14 or later are left out. |
| Universal, both tested | Widest reach. Needs an Intel Mac for live window, recovery and performance tests. |
| Universal, Intel untested | Little build work, but it ships recovery code nobody has run on that hardware |

**Recommendation:** support Apple silicon Macs on macOS 14 or later for 1.0. Rust releases already have this limit, and no Intel test results exist. Intel can be added later without changing a format. Test with a built-in display and one external display, as T4 needs two.

**Blocks:** the test matrix in Q1, the named hardware in Q2 and the release bundle in Q3.
