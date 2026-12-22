# Spacegaucho for macOS

This Swift 6 package is the start of the independent macOS implementation. The installed app still uses the Rust engine and Rune agent. The Swift library has no dependency on either and performs no Accessibility calls, disk writes or window moves.

## Verify window identity

From the repository root, run `scripts/test`. The replay test reads the same [Ghostty fixture](../Tests/Fixtures/ghostty-tab-replacement.json) as the Rust CLI. Both should keep slot 1 when window 101 becomes 102. The Swift test checks the expected decisions without requiring a Rust installation.

A slot belongs to a process launch. A replacement needs one missing slot, one new focused candidate, matching geometry and explicit permission to infer a tab change. The current prototype compares the last observed frame. A future layout engine should supply the intended frame when the observed geometry lags behind a move.

An incomplete or omitted application contributes no evidence. On a complete miss, the slot keeps its place with no active binding. Three further complete misses retire it. This threshold is provisional. A batch with repeated process or window identities is rejected as a whole.

## Next milestones

1. Replay multi-display changes and compute proposed tile frames by slot. Keep focus, ordering and layout weights stable through tab changes.
2. Add read-only macOS observation on a worker. Keep Accessibility handles local and pass only value snapshots to the core. Cover process termination and stale observations before enabling writes.
3. Test durable recovery, interrupted writes and restoration with a fake backend before moving any windows off screen.
4. Build the AppKit host and SwiftUI settings around the tested engine. Keep the existing installation and state intact during development.
