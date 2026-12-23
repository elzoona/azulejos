# Design for a complete tiling manager

How the preview grows from tiling every app to workspaces. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. T3 and the rest of T2: directional navigation, shortcuts, floats and Fullscreen Layout in the host. Then T4 on two displays.
2. W1 to W4: workspaces, then parking.

Every write to a window goes through a [move batch](architecture.md#move-batches). Nothing parks a window before W2 is done.

## Navigation

[Layout](architecture.md#layout) describes the trees. `Navigation` is built and tested in the core but not used by the host yet.

| Rule | Reason in the reference |
| --- | --- |
| Neighbors on one side are chosen by shared edge, nearest first, then most recent focus | #525 |
| A direction with no tile left on this display goes to the nearest display that way, then its closest tile | #356, #396 |

Fullscreen Layout and floats are states beside the tree, so turning them off returns the same tree. Later each workspace has one tree instead of each display.

## Workspaces and parking

A workspace has an opaque ID, a name, a tree, floats, last focus and a home display. A slot belongs to exactly one workspace. A display shows one workspace. The core model does not know how a window is hidden.

A parked window needs its own kind of recovery entry. That is a new version of the [recovery record](architecture.md#recovery-record).

Hiding means parking: moving the window just past a display's bottom corner with one point still on screen, clear of every other display. macOS moves fully off-screen windows back and may hold a titled window higher than asked, so only the horizontal position proves that it is parked. See `parked_frame_clear_of` in [geometry.rs](../reference/rust/src/geometry.rs). A switch shows the incoming windows first, then parks the outgoing ones, and undoes both on failure.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps, starting with a few apps included. See the [walkthrough](../README.md#test-real-windows).
