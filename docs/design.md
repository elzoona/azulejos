# Design for a complete tiling manager

How the preview grows from tiling every app to a complete manager. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. T3 and the rest of T2: directional navigation, shortcuts, floats and Fullscreen Layout in the host. Then T4 on two displays.
2. W3 and W4: Spaces, Mission Control and remembered places.
3. W2: send a window to another Space, if a trial shows that it is reliable.

Every write to a window goes through a [move batch](architecture.md#move-batches).

## Navigation

[Layout](architecture.md#layout) describes the trees. `Navigation` is built and tested in the core but not used by the host yet.

| Rule | Reason in the reference |
| --- | --- |
| Neighbors on one side are chosen by shared edge, nearest first, then most recent focus | #525 |
| A direction with no tile left on this display goes to the nearest display that way, then its closest tile | #356, #396 |

Fullscreen Layout and floats are states beside the tree, so turning them off returns the same tree.

A pinned window floats and stays exactly where the user puts it, also after a restart. macOS has no public way to keep another app's window above all others, so a pin does not promise that.

## Shortcuts

All of them can be changed or turned off in the settings. The defaults come from Rectangle's recommended set, so a window action keeps its keys. Rectangle has no focus commands, and those use its base keys with Shift.

| Default | Action | In Rectangle |
| --- | --- | --- |
| ⌃⌥ and an arrow | Move the tile that way, also onto the next display | Halves |
| ⌃⌥⌘← / ⌃⌥⌘→ | Send the window to the previous or next display. Focus goes with it | The same |
| ⌃⌥↩ | Fullscreen Layout on and off | Maximize |
| ⌃⌥= / ⌃⌥- | Make the tile larger or smaller | The same |
| ⌃⌥⌫ | Balance the split | Restore |
| ⌃⌥⇧ and an arrow | Focus that way, also onto the next display | None, except ⌃⌥⇧↑ for maximum height |

Floating, pinning, turning a split, choosing a layout, the gap and stopping also need defaults that do not collide with these.

## Workspaces

Each display has one fixed workspace. A window never changes display on its own. It moves only when the user moves it, or while its display is disconnected, and then it returns. Opening or closing a window rearranges only the display it is on.

Commands are the same in every mode. Focusing, moving and cycling continue onto the next display.

Shared workspaces that span all displays, like virtual desktops in GNOME, are macOS Spaces with "Displays have separate Spaces" turned off. The owner chose this on 2026-12-23 to keep the manager simple. Spacegaucho has no workspace mode of its own, hides nothing and needs no parking. Its part is:

1. Each Space keeps its own arrangement on every display. Leaving a Space never retires, moves or restores its windows, and returning changes nothing. This holds with separate Spaces on or off.
2. Nothing is written while a Space is changing or Mission Control is open.
3. Sending a window to another Space has no public API. A small optional command may hold the window by its title bar while macOS switches Spaces, as a user would. It moves the pointer and also takes the user to that Space. Try it in a separate script on a disposable window first, and add it only if it is reliable. No private window server calls.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps, starting with a few apps included. See the [walkthrough](../README.md#test-real-windows).
