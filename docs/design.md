# Design for a complete tiling manager

How the preview grows from tiling every app to a complete manager. [Architecture](architecture.md) describes what exists. This describes what comes next and why. When a part is built, move its description there and delete it here.

The Rust app is the source for macOS behavior. Read the code and its [reported cases](../reference/rust/src/app/tests/reported/) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. T4 on two displays.
2. W3 and W4: Spaces, Mission Control and remembered places.
3. W2: one big workspace over all displays.

Every write to a window goes through a [move batch](architecture.md#move-batches).

## Shortcuts

The defaults come from Rectangle's recommended set, so a window action keeps its keys. Rectangle has no focus commands, and those use its base keys with Shift. The commands that Rectangle does not have use ⌃⌥⌘. The [README](../README.md#shortcuts) lists all of them. A new default must avoid both groups, Rectangle's ⌃⌥ letters and the shortcuts of macOS.

A pinned window should also stay where it is after a restart. That comes with W4.

## Workspaces

Each display has one fixed workspace. An option joins all displays into one big workspace. How windows spread over them is not decided.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. The owner tests with everyday apps, starting with a few apps included. See the [walkthrough](../README.md#test-real-windows).
