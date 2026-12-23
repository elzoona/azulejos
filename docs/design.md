# Design for a complete tiling manager

How the preview grows from one app to every app, display and workspace. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. R3 and R4: recovery and move batches that cover several processes.
2. T2 core: the split tree, directional navigation and minimum sizes, as pure values.
3. T1: enroll every eligible app, with exclusions. This joins 1 and 2 in the host.
4. T3, then T4 on two displays.
5. W1 to W4: workspaces, then parking.

Steps 1 and 2 are independent. Nothing writes to a second process before R4 is done. Nothing parks a window before W2 is done.

## Recovery record

One file holds the originals of every process. It replaces the single-process record.

- The new format has an explicit `version`. A record without one is the old format and is still read. It is rewritten only by the next ordinary save.
- An unknown version, damaged JSON or an entry that fails validation blocks new moves and leaves the file untouched. The app says which of these happened.
- Entries are grouped by process identity (PID and launch time). A window ID is unique only among live windows, so the same ID may appear under two launches.
- A save replaces the whole file atomically, as now. Any failed save blocks writes that depend on it.
- Restoring one process never drops the entries of another. An exited process can be cleared alone.
- Later parking adds a kind to an entry. Leave room for it with the version, and do not add it yet.

## Move batches

A batch is a set of moves across processes with one lease and one display snapshot.

1. Check every launch identity, window binding, exclusion, current frame and the displays. Any mismatch cancels the batch before the first write.
2. Save the originals of all windows that will move, in one save.
3. Move and read back each window. Check the lease and the exclusion before each one.
4. On failure, restore what this batch moved and keep the entries that could not be confirmed.

An app that hangs, exits or loses its connection affects its own windows. Windows of other apps are still restored. One-time tiling uses the same path, which closes the lease gap noted in R4.

A refused size is a result, not a failure. The batch reports the actual frame. The layout learns a minimum from it. A window that cannot be read back is a failure.

## Layout tree

Each display area, and later each workspace, has one tree. Leaves are slot IDs. A split has an axis and weighted children, any number of them. The tree never sees windows, processes or displays. It takes a rectangle and returns one rectangle per slot.

| Rule | Reason in the reference |
| --- | --- |
| Dwindle splits the focused tile along its longer side, using the frame it shows, not the one requested | #410 |
| Splits that Dwindle chose are marked and may turn when their container changes shape. Splits the user made never turn | `auto_axis` |
| A tile left alone in a split that the user made keeps that direction for the next window | #611 |
| Columns and rows insert beside the focused tile as equal siblings | Columns layout |
| Removing a tile gives its space to its siblings and collapses single-child splits | `retain.rs` |
| A size the app refuses becomes the minimum of that window. Siblings give up what they can spare | #413, #492 |
| A minimum is capped at the usable area, or it could never fit | `minimums.rs` |
| Neighbors on one side are chosen by shared edge, nearest first, then most recent focus | #525 |
| A direction with no tile left on this display goes to the nearest display that way, then its closest tile | #356, #396 |

Frames are whole points and neighbors share exact seams. The sum of tiles and gaps equals the usable area. If minimums cannot all fit, windows stay reachable: every tile keeps its top-left corner on its display.

Fullscreen Layout and floats are states beside the tree, so turning them off returns the same tree. Dwindle is the default layout. Columns and rows remain.

## Every app

The unit of a session becomes the desktop. Each process is read separately and has its own evidence, so one slow app delays only itself. A process that cannot be read keeps its slots and tiles. Its windows are not written.

All regular apps are included, except this app and an exclusion list. The user sees the exact set before the first start.

## Workspaces and parking

A workspace has an opaque ID, a name, a tree, floats, last focus and a home display. A slot belongs to exactly one workspace. A display shows one workspace. The core model does not know how a window is hidden.

Hiding means parking: moving the window just past a display's bottom corner with one point still on screen, clear of every other display. macOS moves fully off-screen windows back and may hold a titled window higher than asked, so only the horizontal position proves that it is parked. See `parked_frame_clear_of` in [geometry.rs](../reference/rust/src/geometry.rs). A switch shows the incoming windows first, then parks the outgoing ones, and undoes both on failure.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps once T1 is done, starting with a few apps enrolled.
