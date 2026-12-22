# Spacegaucho contributor guide

Spacegaucho is an independent macOS project. Build new behavior in Swift at the repository root. The working Rust/Rune app lives in reference/rust and has its own contributor guide. Use its regression cases to understand macOS behavior. Keep the Swift package independent of Cargo, Rune and the reference tree.

## Development

- Use Swift 6 and target macOS 14 or newer. Keep SpacegauchoCore deterministic. Pass observations and time as values so tests can reproduce failures.
- Keep AppKit and SwiftUI on the main actor. Perform synchronous Accessibility work off the main thread. Keep native handles on their owning threads and outside persisted state. Native callbacks request observation.
- Put regression tests in Tests/SpacegauchoCoreTests and synthetic inputs in Tests/Fixtures. Run scripts/test for quick checks and scripts/check on a Mac before merging. Use scripts/check --no-web to skip website checks. Report local checks in the PR.
- Keep README.md and docs in sync with behavior. The website and changelog still cover the existing Rust application.
- Preserve the reference app's build and unmodified behavior unless explicitly changing it. Run its scripts/check from reference/rust for Rust changes. Root builds must never install or restart the reference app.

## Window safety

- Logical slots own layout, workspace, ordering and focus intent. Physical window IDs can change with native tabs. Preserve slots through ambiguous evidence for a bounded settle period. Only repeated complete observations can prove a missing binding should retire.
- Accept each observation atomically. Never treat timeouts, omitted apps or incomplete lists as evidence of closure.
- Persist original frames durably before parking. Remove recovery entries only after restoration is confirmed and persistence succeeds. Favor restoration on pause, shutdown and failures. Preserve existing state paths and schemas until migration and recovery tests cover the change.
- Prefer deterministic tests. Isolate live test state and use disposable windows only. Disable other window managers before applying frames. Never run the gauntlet or disable Dock shortcuts on an active desk Mac.
- Never expose titles, document paths or native handles in diagnostics, fixtures, snapshots, UI or control responses. Keep the core free of telemetry and network access. Never require disabling SIP.
