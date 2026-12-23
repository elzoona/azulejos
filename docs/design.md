# Design for a complete tiling manager

How the preview grows from tiling every app to a complete manager. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

**What matters most.** It has to work, stay simple and be good with several displays. When a feature needs complicated code or a hack, leave it to macOS and document the limit until there is a better way.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. T4 on two displays.
2. W3 and W4: Spaces, Mission Control and remembered places.

Every write to a window goes through a [move batch](architecture.md#move-batches).

## Shortcuts

The defaults come from Rectangle's recommended set, so a window action keeps its keys. Rectangle has no focus commands, and those use its base keys with Shift. The commands that Rectangle does not have use ⌃⌥⌘. The [README](../README.md#shortcuts) lists all of them. A new default must avoid both groups, Rectangle's ⌃⌥ letters and the shortcuts of macOS.

A pinned window should also stay where it is after a restart. That comes with W4.

## Workspaces

Each display has one fixed workspace. A window never changes display on its own. It moves only when the user moves it, or while its display is disconnected, and then it returns. Opening or closing a window rearranges only the display it is on.

Commands are the same in every mode. Focusing, moving and cycling continue onto the next display.

Shared workspaces that span all displays, like virtual desktops in GNOME, are macOS Spaces with "Displays have separate Spaces" turned off. The owner chose this on 2026-12-23 to keep the manager simple. Spacegaucho has no workspace mode of its own, hides nothing and needs no parking. The owner keeps separate Spaces on, because otherwise a fullscreen video turns the other displays black. That is the main setup to build and test for. Its part is:

1. Each Space keeps its own arrangement on every display. Leaving a Space never retires, moves or restores its windows, and returning changes nothing. This holds with separate Spaces on or off.
2. Nothing is written while a Space is changing or Mission Control is open.

Sending a window to another Space has no public API, so there is no command for it. The user drags the window in Mission Control. See D2 in the [roadmap](roadmap.md#deferred-candidates).

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps, starting with a few apps included. See the [walkthrough](../README.md#test-real-windows).
