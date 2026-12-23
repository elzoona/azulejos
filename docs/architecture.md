# Swift preview architecture

The root Swift package has two products. SpacegauchoCore provides the deterministic tracker, layout planner and move batches with an injectable recovery journal. Spacegaucho hosts the AppKit lifecycle and SwiftUI controls. The disposable Test Windows app is built separately by `scripts/build-preview`. Neither app depends on the Rust reference.

## Snapshot and layout

Simulation uses three synthetic samples. Live previews read a single selected process on a background worker. The host takes its display snapshot on the main actor and converts visible frames to Accessibility coordinates using the primary screen's upper edge. AX objects stay within one synchronous worker operation. [Excluded windows](#excluded-windows) lists which windows are eligible. The adapter dynamically resolves the private `_AXUIElementGetWindow` symbol and fails closed when unavailable.

Process identity combines PID and launch time. The [Ghostty replay](../Tests/Fixtures/ghostty-tab-replacement.json) exercises a physical ID change within one slot. A unique missing slot can transfer to a unique focused candidate at matching geometry when tab matching is enabled. Incomplete observations do not advance retirement. The fourth complete miss retires a missing slot. During automatic tiling a miss counts only when its read starts at least 400 ms after the last counted one ended, so frequent reads cannot shorten this period. An explicit process termination retires its slots immediately. The host takes snapshots on demand or in a serialized loop during automatic tiling. It resets its model when the selected process changes.

A new window that appears exactly on a managed one waits 400 ms, because an app can list both tabs for a moment while it changes them. If the managed window leaves, the new one is its tab. If both stay, it gets its own slot. This also delays a real new window that opens at the same frame.

A window ID that returns within the settle period of the same process launch is treated as the same window. macOS offers nothing to tell a reused ID from a window that was briefly missing. After a confirmed close the ID gets a new slot. A saved original under that ID is kept, because a returning window is far more likely than a reused ID. A different launch never inherits slots.

## Excluded windows

`Exclusion.classify` in the core is the only eligibility rule. The adapter reads the attributes and reports every window it can identify as eligible with a frame or excluded with a reason. A window that cannot be read fails the whole read, so it is never taken for closed or excluded. After four failed reads the session ends, as before.

| Reason | Source | Siblings |
| --- | --- | --- |
| Hidden | `AXHidden` on the app. Covers all its windows, listed or not | Fill at once |
| Minimized | `AXMinimized` | Fill at once |
| Fullscreen | `AXFullScreen` | Fill at once |
| Auxiliary | Any subrole except a standard window, or a window level above normal | Stay |
| Modal | `AXModal` | Stay |
| Fixed | Position or size cannot be set | Stay |

A window that was never managed gets no slot, so dialogs do not disturb the tiles. A managed window that becomes excluded keeps its slot, order, weight, home display and first original. For the last three reasons it is still visible in its tile, so siblings filling that space would cover it.

The slot lasts as long as the window does, with no time limit. If the window then leaves every list, the usual settle period confirms the close. Accessibility lists only the current Space, so the adapter also asks the window server which windows exist (`CGWindowListCopyWindowInfo`, IDs, owners and levels only). It includes background tabs and closed windows that an app keeps, so it cannot prove a window is open. It is used in two cases: a hidden, minimized or fullscreen window that is not listed is kept, and when no eligible window is listed at all, no slot counts a miss. A window that an app keeps after closing it can therefore hold an unseen slot until another window appears. Windows split across several desktops still lose their slots after the settle period, which is W3.

Excluded windows are never written. The state is read again before each write. If a window becomes excluded during a pass, the pass stops, counts as an incomplete read and runs again. Restoration skips excluded windows, keeps their entries and says so. It never unminimizes a window or leaves fullscreen. The Activity Log records a count per reason.

Known limits: a tab selected while its group is fullscreen returns as a new tile at the end. Browser popups that present themselves as standard windows are tiled until there are app rules (U1).

The planner assigns each slot to the display with the greatest initial overlap. If that display disappears, it temporarily uses an available display and retains the home assignment. Tab replacement preserves slot order, weight and focus intent. Each display splits its usable area independently, including outer and inner gaps. The UI uses equal weights. The previous and next shortcuts choose a bound window in display and slot order, request AXRaise on the worker and activate the selected process on the main actor.

## Activity Log

The manager sends events to a bounded main-actor log shared with a separate SwiftUI window. Failures name the selected app when known. AX failures retain the call name, requested attribute, symbolic status and raw code. The log excludes observed values, process and window IDs, paths and arbitrary error descriptions. Restore attempts all remaining windows and saves unresolved entries before surfacing the first failure. Only an explicit copy action writes to the clipboard.

## Automatic sessions

The host requires explicit consent for all eligible windows of one process launch. It registers six Carbon hotkeys as a group before starting. A registration failure releases any partial registrations. No Dock shortcuts are disabled. The [shortcut table](../README.md#automatic-tiling-and-shortcuts) lists the bindings.

Each pass observes and reconciles the process on a worker, compares the proposed layout with current geometry and writes only changed frames. [Observation loop](#observation-loop) describes when passes run. New windows join the layout and missing slots retain their space through the settle period. The planner retains the last target for native-tab matching even across missing observations.

The journal keeps each window's first pre-tiling frame across reflows. Newly managed windows are added before movement. A confirmed tab replacement carries the original frame to the new physical ID. A window that first appears exactly in a tile, such as the tab left behind when another is dragged out, takes that tile's original, because its own frame is one the manager wrote. Closed, minimized, hidden and fullscreen windows can leave pending recovery entries. Show the window and retry, or clear obsolete entries only after the original app exits. Stop, quit, app exit, lost Accessibility access, four consecutive incomplete observations, a failed move or a refused size end the session and trigger restoration. A read that fails before any move, or a window that moves during the read, is an incomplete observation and is retried after 400 ms. Once a pass has moved a window, any failure counts as a failed move, including a failed readback. The engine reports a refused size as a result, and the host ends the session, because the layout cannot use minimum sizes yet. This changes with T2. A refused focus change is logged and does not end the session. Without Accessibility access restoration fails, the journal stays, and the message asks for access before a retry.

## Observation loop

`ObservationSchedule` in the core decides when a pass runs and whether its result counts. It takes events, times and outcomes as values. `ObservationLoop` drives it on the main actor. `Manager` keeps consent, shortcuts, UI state and restoration. Passes, restores, previews and one-time tiling share one serial worker queue.

Events only request a pass. They come from window notifications, app hide, unhide, activation and exit, display changes, and sleep and wake. An `AXObserver` runs on its own thread, which owns every handle it uses. If any notification cannot be registered the session continues with faster polling.

| Timing | Value | Reason |
| --- | --- | --- |
| Quiet period | 50 ms | Groups the events of one change |
| Burst limit | 200 ms | Constant events cannot postpone a pass |
| Rest after a pass | 200 ms | Constant events cause at most five passes a second |
| Rest after a write | 400 ms | Our own writes send events. They cause one confirming pass, and an app that resists its frame is written no faster than by polling |
| Retry, settling, or missing notifications | 400 ms | The original polling interval, which the settle period and the four read attempts depend on |
| Fallback poll | 2 s | Finds changes whose notification was lost, at a fifth of the previous idle cost |
| Display settling | 500 ms, at most 2 s | Displays disappear and return in steps |
| Held mouse button or no display | 100 ms | Checks again soon after release |

Shortcuts and settings changes skip the quiet period and both rests, but not a retry delay or display settling.

Each pass has a generation and a lease. Stop, a display change, sleep and wake make the pass stale and revoke its lease. The worker checks the lease before it saves the journal and before every move, so at most the move under way completes. A stale result is never committed. Frames it already changed keep their journal entries. The next pass starts from the last committed layout, plus the window identities and written frames that the stale pass left behind. Without them, a tab change before the next pass would look like a new window whose original is our own tile. Missing windows get a new settle period. The host also compares displays when a pass returns, in case the change event is late. No pass runs during sleep. After wake the first pass waits for displays to settle, reads everything again and gives missing windows a new settle period.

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

`MoveBatch` moves windows of any number of processes under one lease and one display snapshot. The host still gives it one process. One-time tiling uses it. An automatic session writes in `Automatic.reflow`, which follows the same rules for its single process but leaves restoration to the host.

1. The record on disk must be the one the caller names, which is empty for one-time tiling. Anything else is unresolved recovery.
2. Every process is opened by its exact launch. Every window must still be listed, eligible and at its planned frame. That frame and the target must be on a display of the snapshot. Any mismatch cancels the batch before the first save.
3. The originals of all windows that will move are saved at once. A window that already has an entry keeps it. A window already at its target is neither saved nor written.
4. Each window is checked for an exclusion, written after a lease check, and read back.
5. On failure, the batch puts each window it wrote back where it found it. It retires only the entries it added, and only for windows that were confirmed or never written.

A size that the app refuses is a `MoveResult` with the actual frame. One-time tiling keeps it and says how many windows have another size. A window at another position, or one that cannot be read back, is a failure. The frame is read once, directly after the write, so an app that resizes with a delay can report a frame that is not final.

The lease also applies to the rollback. After a display change the old snapshot proves nothing, so the batch writes nothing more and keeps the entries. The host then restores with the current displays. During one-time tiling a display change, sleep or lock revokes the lease, and the host compares the displays again when the batch returns.

An app that hangs or exits fails the batch and keeps its own entries. The other apps' windows are still put back. If the save after a rollback fails, extra entries stay for windows that are already back, which is harmless.

Each write resizes, positions and resizes the window again. The second resize is needed because macOS limits the first to the space available at the old position.

### Recovery record

The preview holds an exclusive session lock in `~/Library/Application Support/Spacegaucho Swift Preview/`. The private `restore.json` contains only a format version, process identities, physical window IDs and original frames. Entries are grouped by process launch (PID and launch time), so the same window ID can appear under two launches. Writes use a mode-0600 temporary file, synchronization and atomic rename. If a save fails, the old or the new record is whole on disk, and nothing that depends on it is written. The preview never touches the installed app's recovery data.

```json
{"version":2,"processes":[{"process":{"pid":42,"launchedAt":100},"originals":[{"id":1,"frame":[[0,0],[600,400]]}]}]}
```

A record without a version is the earlier format with one process at the top level. It is still read, and only the next ordinary save rewrites it. An earlier preview refuses the new format.

The preview keeps `settings.json` beside the recovery record. Only the copy holding the session lock writes it, and an invalid file is never overwritten.

The preview does not move windows if it cannot use the record. It leaves the file unchanged, and even a save refuses to replace it. `RecoveryError` keeps the reasons apart, and the panel names each one:

| Reason | Meaning |
| --- | --- |
| `inUse` | Another copy holds the session lock |
| `unreadable` | The file or its folder cannot be opened |
| `damaged` | Not the expected JSON |
| `invalid` | An entry cannot be right: a repeated process or window, no windows, ID or PID zero, or an unusable frame |
| `unknownVersion` | Written by a version this copy does not know |

### Restoration

`Moves.restore` opens each process by its exact launch. An app that cannot be opened, a window that fails, or an original on a missing display keeps its own entries. Everything else is still restored. Entries are removed in one save at the end, and only for windows whose frame was read back. Repeating it is safe, because a window that is already back is not written. It has no lease. The host passes the displays that are present when it starts.

A normal quit attempts restoration of moves initiated in this run. After an interruption the next launch waits for explicit restoration. Reconnect missing displays and expose the original windows first. Restoration uses the original physical IDs. A minimized, hidden or fullscreen window keeps its entry until it is shown and restoration is repeated. If a window has closed or changed identity, its entry may remain until the original process exits. The preview does not infer a replacement during recovery. Once the process has exited, use **Clear if app exited**. It drops the entries of apps that certainly exited and keeps those of all others. Do not delete a pending journal.

## Verification and next steps

Run `scripts/test` for deterministic scenarios including display reconnects, tab replacement, stale frames, partial rollback, failed saves and private journal replay. `BatchTests.swift` numbers every connection, read, save and move of a batch and a restore, then fails each one before and after its effect, and in pairs. Follow the [manual test](../README.md#test-real-windows) for isolated live qualification. The tests use fake windows and shortcut registration. Validate native key delivery, app focus and frame changes on an isolated test desktop. Workspace parking remains future work.
