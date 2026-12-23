# Design for a complete tiling manager

How the preview grows from one app to every app, display and workspace. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. T2 core: the split tree, directional navigation and minimum sizes, as pure values.
2. T1: enroll every eligible app, with exclusions. This joins the tree and the [move batches](architecture.md#move-batches) in the host.
3. T3, then T4 on two displays.
4. W1 to W4: workspaces, then parking.

Every write to a window of a multi-app session goes through a move batch. Nothing parks a window before W2 is done.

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

A pass writes one [move batch](architecture.md#move-batches) per process, all under the same lease, because a batch is undone as a whole. A failing app then loses only its own changes. A batch across processes is for actions that must happen together, such as a workspace switch.

All regular apps are included, except this app and an exclusion list. The user sees the exact set before the first start.

## Workspaces and parking

A workspace has an opaque ID, a name, a tree, floats, last focus and a home display. A slot belongs to exactly one workspace. A display shows one workspace. The core model does not know how a window is hidden.

A parked window needs its own kind of recovery entry. That is a new version of the [recovery record](architecture.md#recovery-record).

Hiding means parking: moving the window just past a display's bottom corner with one point still on screen, clear of every other display. macOS moves fully off-screen windows back and may hold a titled window higher than asked, so only the horizontal position proves that it is parked. See `parked_frame_clear_of` in [geometry.rs](../reference/rust/src/geometry.rs). A switch shows the incoming windows first, then parks the outgoing ones, and undoes both on failure.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps once T1 is done, starting with a few apps enrolled.
