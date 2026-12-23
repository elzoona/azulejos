# Swift preview architecture

The root Swift package has two products. SpacegauchoCore provides the deterministic tracker, layout planner and move coordinator with an injectable recovery journal. Spacegaucho hosts the AppKit lifecycle and SwiftUI controls. The disposable Test Windows app is built separately by `scripts/build-preview`. Neither app depends on the Rust reference.

## Snapshot and layout

Simulation uses three synthetic samples. Live previews read a single selected process on a background worker. The host takes its display snapshot on the main actor and converts visible frames to Accessibility coordinates using the primary screen's upper edge. AX objects stay within one synchronous worker operation. Only standard, resizable, movable, non-minimized, non-fullscreen windows are eligible. The adapter dynamically resolves the private `_AXUIElementGetWindow` symbol and fails closed when unavailable.

Process identity combines PID and launch time. The [Ghostty replay](../Tests/Fixtures/ghostty-tab-replacement.json) exercises a physical ID change within one slot. A unique missing slot can transfer to a unique focused candidate at matching geometry when tab matching is enabled. Incomplete observations do not advance retirement. The fourth complete miss retires a missing slot. During automatic tiling a miss counts only when its read starts at least 400 ms after the last counted one ended, so frequent reads cannot shorten this period. An explicit process termination retires its slots immediately. The host takes snapshots on demand or in a serialized loop during automatic tiling. It resets its model when the selected process changes.

The planner assigns each slot to the display with the greatest initial overlap. If that display disappears, it temporarily uses an available display and retains the home assignment. Tab replacement preserves slot order, weight and focus intent. Each display splits its usable area independently, including outer and inner gaps. The UI uses equal weights. The previous and next shortcuts choose a bound window in display and slot order, request AXRaise on the worker and activate the selected process on the main actor.

## Activity Log

The manager sends events to a bounded main-actor log shared with a separate SwiftUI window. Failures name the selected app when known. AX failures retain the call name, requested attribute, symbolic status and raw code. The log excludes observed values, process and window IDs, paths and arbitrary error descriptions. Restore attempts all remaining windows and saves unresolved entries before surfacing the first failure. Only an explicit copy action writes to the clipboard.

## Automatic sessions

The host requires explicit consent for all eligible windows of one process launch. It registers six Carbon hotkeys as a group before starting. A registration failure releases any partial registrations. No Dock shortcuts are disabled. The [shortcut table](../README.md#automatic-tiling-and-shortcuts) lists the bindings.

Each pass observes and reconciles the process on a worker, compares the proposed layout with current geometry and writes only changed frames. [Observation loop](#observation-loop) describes when passes run. New windows join the layout and missing slots retain their space through the settle period. The planner retains the last target for native-tab matching even across missing observations.

The journal keeps each window's first pre-tiling frame across reflows. Newly managed windows are added before movement. A confirmed tab replacement carries the original frame to the new physical ID. Closed or minimized windows can leave pending recovery entries. Unminimize and retry, or clear obsolete entries only after the original app exits. Stop, quit, app exit, lost Accessibility access, four consecutive incomplete observations or a failed move end the session and trigger restoration. A read that fails before any move, or a window that moves during the read, is an incomplete observation and is retried after 400 ms. Once a pass has moved a window, any failure counts as a failed move, including a failed readback. A refused focus change is logged and does not end the session. Without Accessibility access restoration fails, the journal stays, and the message asks for access before a retry.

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

Each pass has a generation and a lease. Stop, a display change, sleep and wake make the pass stale and revoke its lease. The worker checks the lease before it saves the journal and before every move, so at most the move under way completes. A stale result is never committed. Frames it already changed keep their journal entries, and the next pass starts from the last committed state. The host also compares displays when a pass returns, in case the change event is late. No pass runs during sleep. After wake the first pass waits for displays to settle, reads everything again and gives missing windows a new settle period.

## Recovery and limitations

The one-time mode applies a single explicit operation. The host checks the display snapshot and reopens the exact process. The coordinator verifies selected window IDs and original frames before committing the recovery record. It then resizes, positions and resizes each window again, then checks the result. The second resize is needed because macOS limits the first to the space available at the old position. A mismatch triggers rollback. Some apps constrain size, delay readback or replace their physical windows, which may prevent a successful operation.

The preview keeps `settings.json` beside the recovery record. Only the copy holding the session lock writes it, and an invalid file is never overwritten.

The preview holds an exclusive session lock in `~/Library/Application Support/Spacegaucho Swift Preview/`. The private `restore.json` contains only the process identity, physical window IDs and original frames. Writes use a mode-0600 temporary file, synchronization and atomic rename. Restoration removes only confirmed entries, retaining failed ones for retry. A failed journal update blocks further tiling while a record remains. A malformed record prevents live use. The preview never touches the installed app's recovery data.

A normal quit attempts restoration of moves initiated in this run. After an interruption the next launch waits for explicit restoration. Reconnect missing displays and expose the original windows first. Restoration uses the original physical IDs. If a window has closed or changed identity, its entry may remain until the original process exits. The preview does not infer a replacement during recovery. Once the process has exited, use **Clear if app exited**. Do not delete a pending journal.

## Verification and next steps

Run `scripts/test` for deterministic scenarios including display reconnects, tab replacement, stale frames, partial rollback, failed saves and private journal replay. Follow the [manual test](../README.md#test-real-windows) for isolated live qualification. The tests use fake windows and shortcut registration. Validate native key delivery, app focus and frame changes on an isolated test desktop. Workspace parking remains future work.
