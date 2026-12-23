# Spacegaucho Swift roadmap

**Next task — P2 and T4, which the owner tests with a few everyday apps. Then W3.** See the [order of work](design.md#order-of-work). Read [AGENTS.md](../AGENTS.md) and [architecture](architecture.md) first.

**Proposed 1.0 outcome.** A macOS 14+ user can install a signed Swift app, grant Accessibility access, tile multiple apps across displays, navigate workspaces, configure rules and shortcuts, and recover every managed window after interruption. The app remains usable without Screen Recording, SIP changes or telemetry. The Rust app supplies behavior examples and migration cases. Decide feature parity explicitly in P3.

## How to resume

Work top to bottom unless a section lists an earlier starting point. Each checkbox has a stable ID and a result to verify. Split large items into smaller checkboxes under the same ID as needed. Keep the ID when moving work. A checked item means the stated evidence exists. Live tests and publishing are separate tasks.

For each change, add the regression, run the [checks](../AGENTS.md#verification), update affected user docs, then tick the item and append a test name, document link or qualification record. Update **Next task**. If interrupted, leave the item unchecked and add a line under it with the partial change, failing command or missing evidence, and next action. Keep machine-specific data and real window details out of handoffs.

## 0 · Baseline in the Swift checkout

- [x] B1 — Simulation (removed with B13), rows and columns, per-display layout and one-time placement. One-time placement was removed with T1. See [arrangement](../Sources/SpacegauchoCore/Arrangement.swift) and `displaysReconnectAndTabKeepsWeightedSlot`.
- [x] B2 — Atomic slot tracking with bounded complete misses and tab replacement. See [tracker tests](../Tests/SpacegauchoCoreTests/WindowTrackerTests.swift) and `ghosttyReplayPreservesSlot`.
- [x] B3 — Single-process journal, exclusive session, rollback and retry. See `partialFailureRestoresEarlierMoves`, `relaunchReadsPrivateJournalAndRefusesCorruption` and `recoveryIsExclusiveAndWaitsForConfirmation`.
- [x] B4 — Opt-in single-app polling, reflow and six shortcuts. See [manager tests](../Tests/SpacegauchoCoreTests/ManagerTests.swift) and [preview tests](../Tests/SpacegauchoCoreTests/PreviewTests.swift). Native delivery and restoration still need P2.

- [x] B5 — [Preview signing](../README.md#keep-accessibility-permission-across-rebuilds) selects an Apple Development identity. `scripts/test-preview-signing` covers fallback, multiple identities, explicit selection and downgrade protection.
- [ ] B6 — On a Mac with an Apple Development identity, verify the designated requirement and Accessibility permission after two different signed builds. Local verification pending certificate creation in Xcode.

- [x] B7 — [Local preview signing](../README.md#local-certificate-without-full-xcode) supports a pinned login Keychain identity. `scripts/test-preview-signing` covers explicit selection, overrides and rejection of a mismatched or expired identity.
- [x] B8 — After a fresh grant, `scripts/check-accessibility` reported granted on debug, release and restored debug at the same bundle path without another grant. Debug and release had distinct code hashes, identical designated requirements and passed strict signature verification. See the [permission check](../README.md#local-certificate-without-full-xcode). This checks authorization only. Live window behavior remains P2.

- [x] B9 — [Activity Log](../README.md#inspect-a-failure) captures snapshot failure details and copies entries. See `failedSnapshotIsCopyableAfterAnotherEvent` and `activityIsBoundedAndDoesNotCopyErrorPayloads`. Reproduce the original Test Windows failure during P2 to identify the live AX response.
- [x] B10 — Tall targets are resized again after moving because macOS clips a resize at the old position. See `tallTargetSurvivesResizeClippingAtOldPosition`. Live tiling confirmation remains P2.
- [x] B11 — `scripts/build-preview` refuses to replace running preview apps and leaves only app bundles in its output. Errors name the selected app. See `failedSnapshotIsCopyableAfterAnotherEvent`.
- [x] B12 — `scripts/build-preview` signs both apps with hardened runtime. Verified the runtime flag and a permission-check launch on an isolated ad hoc build.

- [x] B13 — **Simulate** is removed, since the preview shows real windows. The [diagram](../Sources/Spacegaucho/Diagram.swift) labels each display with its name and each tile with its app, never with a window title. See `theDiagramNamesDisplaysAndAppsOnly`.
- [x] B14 — A window that reached below the Dock or the bottom of its display gets its full height back on restore. Before, macOS cut it off, its entry never resolved and tiling could not start again. The first fix missed the Dock, and the owner's window stayed 7 points short. A window that filled its display is accepted one point short, which is the most macOS allows. The order of calls was confirmed on a disposable window. See `aWindowBelowTheUsableAreaIsRestoredWhole` and `aWindowThatFilledItsDisplayIsRestoredOnePointShort`. Confirmation with the preview remains P2.
- [ ] B15 — A window taller than the usable area cannot get its full height back, so its entry blocks tiling. The log says so. This can also happen when the Dock moves to its display. Decide with the owner how to accept the frame it has. Never drop the entry silently.
- [x] B16 — Errors in the Activity Log say what went wrong in words. A failed move gives the wanted frame, the actual one and the usable area. A restore reports every window it could not put back, and how many are left per app. See `aWindowTallerThanItsDisplayKeepsItsEntryAndSaysWhy` and `missingDisplayKeepsOnlyItsOwnEntries`.

## 1 · Qualify the preview

- [x] P1 — In `ManagerTests.swift`, reuse the fake backend and journal to fail the second move and then fail a restore during `Automatic.reflow` and its caller's cleanup. Assert no failed revision commits, original frames survive, retry restores only outstanding entries and shortcuts are released. Exercise stop and quit during an in-flight tick in `PreviewTests.swift` with a controllable worker.
  - Evidence: `failedReflowUndoesItsOwnMovesAndKeepsTheFirstOriginals`, `failedMovesUndoOnlyTheirPassAndARestoreCanBeRepeated`, `stopDuringTickReleasesShortcutsThenRestoresAfterTheWorkerFinishes` and `quitDuringTickRepliesOnceAfterRestoration`. Native behavior remains P2.
- [ ] P2 — Follow the [preview walkthrough](../README.md#test-real-windows) on an isolated Mac. Record OS, display setup and pass/fail for app choice, automatic admission, focus, gap, axis, shortcut conflict, stop, quit and interruption/relaunch. Compare original and restored frames. Record failures as synthetic regressions.
  - From R2: also check minimize, hide, fullscreen, Space switches, locking the screen and waking while locked. Watch for a session that ends while a window leaves fullscreen, since a write during that animation can fail its readback. No unit test runs the Accessibility adapter.
  - Partial, 2026-12-23, by the owner with iTerm2 on macOS 27.2.1 and three displays: tiling matched the preview, two or more windows shared a display, and Stop and restore put every window back. The terminals seemed to settle. Not tested: focus shortcuts, a second app, quit, interruption and relaunch, display changes, sleep, lock and Spaces.
  - Partial, later the same day: the owner used the build with commands, shortcuts and dragging and reported that it works great, without a list of what was tried.
- [ ] P3 — Create `docs/compatibility.md` from the reference [controls](../reference/rust/docs/controls.md), [configuration](../reference/rust/docs/configuration.md) and [limitations](../reference/rust/docs/limitations.md). Map each feature to a roadmap ID, supported behavior or explicit deferral. Resolve workspace modes, config import, CLI compatibility and supported hardware before committing public formats.
  - Partial: [compatibility draft](compatibility.md) maps every feature. The owner settled workspace modes, settings, CLI and hardware in its [decisions](compatibility.md#decisions). Next: place or drop the [features without a roadmap ID](compatibility.md#features-without-a-roadmap-id).
- [x] P4 — Independently verify website CI after the repository reorganization. The full check failed in `website/scripts/prerender.mjs` when the root `changelog` directory was absent. Confirm the intended source of release history and rerun `scripts/check` with Bun 1.3.14. This does not block Swift development.
  - Evidence: the owner removed root `changelog/`. The release-history page is gone and its old links redirect home. With Bun 1.3.14 on a clean copy without `changelog/`, website install, audit, build and all 20 tests pass. The Swift part of `scripts/check` ran separately. CI has not run on this branch.

## 2 · Reliable observation and recovery

- [x] R1 — Separate the observation loop from `Manager.swift`. Inject time, sample delivery and cancellation. Coalesce AX, application and display events with a bounded polling fallback. Replay bursts, delayed results, permission loss and sleep/wake. Only one writer may run and stale results must never trigger a move.
  - Evidence: `ScheduleTests.swift` and `ObservationTests.swift` replay bursts, delayed results, permission loss, sleep and wake. See `burstsAndDelayedResultsRunOnePassAtATime`, `passThatGoesStaleBetweenWritesStopsAndStaysRecoverable`, `resultAfterADisplayChangeNeverWrites`, `permissionLossEndsTheSessionAndKeepsOriginals` and `sleepSuspendsPassesUntilAFreshReadAfterWake`. `repeatedlyFailedMovesSetTheAppAside` separates failed moves from incomplete reads. Design and timings are in [observation loop](architecture.md#observation-loop). Real notification delivery, sleep and permission changes remain P2.
- [x] R2 — Extend `Accessibility.swift` and tracker fixtures for minimized, hidden, fullscreen, modal, non-resizable and temporarily inaccessible windows. Distinguish exclusion from closure. Replay ambiguous tabs, detach, process restart and ID reuse from [reported cases](../reference/rust/src/app/tests/reported/). Assert stable slot ownership and no duplicate tiles.
  - Evidence: `ExclusionTests.swift`, `ReportedCaseTests.swift` and 24 [replays](../Tests/Fixtures/reported-cases.json), each checked for one slot per window, no overlapping tiles and no write to an excluded window. `emptyListsBehindALockedScreenKeepEverySlot` and `tabSwitchAfterADiscardedPassKeepsSlotAndFirstOriginal` cover the two gaps found in R1. Rules are in [excluded windows](architecture.md#excluded-windows).
- [x] R3 — Design versioned multi-process recovery in `Recovery.swift` and `FileJournal.swift`. Test old preview records, unknown versions, corruption, lock contention, interrupted replacement and disk errors using temporary directories. Preserve readable originals and block writes when recovery is uncertain.
  - Evidence: `RecordTests.swift`. See `recordWithoutAVersionLoadsAndIsRewrittenOnlyByASave`, `unusableRecordBlocksMovesAndStaysUntouched` (22 files), `aSecondCopyIsToldApartAndNeverTouchesTheRecord`, `interruptedReplacementLeavesTheOldRecord`, `diskErrorLeavesOneWholeRecordAndCanBeRetried` and `realFileErrorsAreReported`. In the host, `pendingRecordOfTwoAppsRestoresOneAndClearsTheOther` and `clearingAnExitedAppKeepsTheOthers`. The format is in [recovery record](architecture.md#recovery-record).
- [x] R4 — Coordinate a batch across two fake processes. Validate launch identities, bindings, frames and display generation before applying. Inject failure before and after every save, move and readback. On restart restore only verified owners, preserve unresolved entries and prove repeated recovery is safe.
  - From R1: one-time tiling has no lease, so a display change partway through does not stop it. Cover it when batches validate display generation.
  - Evidence: `BatchTests.swift` fails every operation of a two-app batch before and after its effect: `everyFailurePointOfABatchIsRecoverable`, `everyPairOfFailuresIsRecoverable`, `everyFailurePointOfARestoreIsRecoverable` and `diskErrorsDuringABatchAreRecoverable`. Each run ends with a restart and two restores. Every fake write checks that its original is saved. See also `anyMismatchCancelsBeforeTheFirstWrite` and `onlyTheVerifiedLaunchIsRestored`. The note from R1 ended with one-time tiling, which T1 removed. Rules are in [move batches](architecture.md#move-batches). Behavior with real apps remains P2 and T4.

**Exit check.** A replay with a timed-out app, replaced tab and partial write leaves no unjournaled move. Require R4 before enabling multi-app writes.

## 3 · Everyday tiling

- [x] T1 — Add explicit multi-app enrollment and exclusions. Preview the exact managed set before activation. Test new windows, app exit/relaunch and removal from management. Excluded and unconfirmed apps receive zero writes.
  - Evidence: [Automatic](../Sources/SpacegauchoCore/Automatic.swift) runs any number of apps, each with its own reads, batch and failures. Rules are in [automatic sessions](architecture.md#automatic-sessions). In the core see `aHungAppKeepsItsTilesAndStopsNobody`, `exitRetiresSlotsAndEntriesAtOnceAndARelaunchIsNew`, `releasingAnAppRestoresItAndNeverTouchesItAgain`, `anAppWhoseMovesFailIsUndoneThenSetAside`, `everyFailurePointOfATwoAppPassIsRecoverable` and `longRandomSessionsKeepEveryInvariant` (300 seeds). In the host see `thePreviewShowsTheExactSetAndExcludedAppsAreNeverRead`, `anAppThatStartsAfterThePreviewNeedsAnotherConfirmation`, `excludingARunningAppRestoresItAndSavesTheChoice` and `anAppOpenedLaterFollowsTheSetting`. `fortyIdleAppsCostAFewReadsAndAreAllPolled` bounds idle reads. Real apps remain P2 and T4.
- [x] T2 — Extend layout and navigation with reorder, directional focus, resize, float/retile, pin, maximize/return, sending a window to another display and the layouts selected in P3. Test minimum sizes, gaps, mixed scales, negative origins and display reconnect. Impossible plans must leave windows reachable.
  - Evidence: each display uses one [Tiling](../Sources/SpacegauchoCore/Tiling.swift) with learned minimum sizes. See [layout](architecture.md#layout), [edits](architecture.md#edits) and [floats and pins](architecture.md#floats-and-pins). `CommandTests.swift` covers every command, among others `directionalFocusFollowsFramesAcrossDisplays`, `sizesBalanceTurnAndFullscreenLayout`, `editsWhileADisplayIsAwayDoNotReachItsTree`, `editsReachTheShownPartOfANestedTree`, `aFloatComesBackWithItsDisplay` and `aPinnedWindowStaysPut`. Sizes and reconnects are in `refusedSizesSettleWithinOnePass`, `terminalsThatRoundTheirSizeSettle` and `treesReturnAfterADisplayWasAway`. `longRandomSessionsKeepEveryInvariant` runs every command with floats, pins, negative origins and fractional areas. Maximize is Fullscreen Layout. Floats and pins last for the session until W4. Real windows remain P2 and T4.
- [x] T3 — Route keyboard, menu and pointer actions through shared commands. Test drag/resize ownership, focus refusal, repeats, shortcut collisions and secure input. Pause and quit must release registrations and restore windows even after an error.
  - Evidence: [commands](architecture.md#commands) and [pointer](architecture.md#pointer). `aCommandIsCarriedOutOnceHoweverOftenPassesAreDiscarded`, `aCommandWaitsForAnAppAndIsGivenUpAfterAWhile`, `theQueueIsBounded`, `aFocusCommandSurvivesADiscardedPass` and `focusSurvivesARetryAndItsRefusalDoesNotEndTheSession` cover the queue. `aDragIsReadOnceTheButtonIsReleased`, `aLateCorrectionAfterADropIsNoGesture` and `aGestureSurvivesADiscardedPass` cover the pointer. `ShortcutTests.swift` covers collisions, refusals, other keyboards and secure input. `stopDuringTickReleasesShortcutsThenRestoresAfterTheWorkerFinishes` and `quitDuringTickRepliesOnceAfterRestoration` cover stop and quit after errors.
  - Not checked without a real desktop: delivery of the keys, conflicts with other apps, secure input and dragging. They are part of P2. There is no preview while dragging.
- [x] T5 — Take a tile to an edge of a display with the pointer to give it that half, or all of the display at the top, as in Rectangle. See [pointer](architecture.md#pointer), `aTileTakenToAnEdgeGetsThatHalf`, `anEdgeOfAnotherDisplayTakesTheTileThere`, `edgesAreThoseOfTheWholeDisplay`, `aSnapSurvivesADiscardedPass` and `theLastPointerWithTheButtonDownDecidesASnap`. Real dragging is part of P2.
- [ ] T6 — Show where a dragged tile will land before the button is released, for edges, docks and swaps.
- [ ] T4 — Repeat P2 with two disposable processes and two displays. Verify manual changes settle without oscillation, inactive apps do not steal focus and disconnect/reconnect preserves placement. Record results in the compatibility matrix.

## 4 · Workspaces

The owner chose one fixed workspace per display on 2026-12-23. Shared workspaces are [macOS Spaces](design.md#workspaces), so no window is ever hidden or parked. The model of numbered workspaces that was built for W1 is kept on the branch `t3/pure-workspace-model` and is not part of the app.

- [x] W1 — Give each display one fixed workspace. It keeps its tiles while the display is disconnected.
  - Evidence: [Arrangement](../Sources/SpacegauchoCore/Arrangement.swift), `treesReturnAfterADisplayWasAway` and `longRandomSessionsKeepEveryInvariant`. Real displays remain T4.
- W2 — Moved to D2. Its ID is not used again.
- Rule for all modes: a window changes display only by a command, a drag or while its display is missing. Opening and closing others, changing the layout or the mode never moves one to another display.
- [ ] W3 — Keep one arrangement per macOS Space on every display, with "Displays have separate Spaces" on and off. Hold changes while a Space changes or Mission Control is open. Study `spaces.rs` and `space_transition.rs` in the reference. Test apps with windows on several Spaces, a display that leaves on another Space, and stopping while windows are on another Space. No window may be moved during a change, and none may lose its tile or its saved original.
- [ ] W4 — Put windows back where they were after an app or the Mac restarts: display, place in the tree, size, float and pin. Save no window titles or document paths.

## 5 · Product experience and migration

Settings design can start after P3.

- [ ] U1 — Define validated preferences, app rules, workspace routing and shortcut overrides. Test defaults, conflict reporting, atomic saves, reload and invalid input retaining the last good configuration.
  - Partial: `settings.json` saves the layout, the gap, which apps are tiled and the shortcuts, with conflicts reported in a pane. See `settingsStartWithDefaultsAndSurviveRelaunch` and `invalidSettingsUseDefaultsAndStayUntouched`. Rules, routing and live reload remain.
- [ ] U2 — Build menu-bar status, onboarding, permission repair, settings, login opt-in and recovery UI. Make pause and restore reachable by keyboard. Verify VoiceOver labels, reduced motion, denied access and first launch with a pending journal.
  - Partial: a small menu bar item came with T3. See [MenuBar](../Sources/Spacegaucho/MenuBar.swift). Onboarding, login, permission repair and recovery there remain.
- [ ] U3 — Placeholder: no CLI is planned for now. When it is revisited, implement the control interfaces accepted then. Test malformed requests, caller restrictions, redacted status, command equivalence with UI actions and a recovery path when normal management cannot start.
- [ ] U4 — Document and test upgrade, rollback and uninstall with isolated copies of recovery fixtures. Require old sessions restored before takeover. The Rust configuration is not imported. Verify it is never read or changed.

## 6 · Release and support

- [ ] Q1 — Add CI coverage for Swift tests, packaging and a clean build without the reference tree. Verify minimum and current supported macOS versions. Test missing private AX symbols and document degraded behavior.
- [ ] Q2 — Establish measured budgets for idle CPU, memory, new-window latency and switching on named test hardware. Run a sustained churn and recovery test. Record baselines, thresholds and regressions without private window data.
- [ ] Q3 — Build a release bundle with stable identity, signing, notarization and verification. Rehearse clean install, upgrade, failed upgrade and rollback on an isolated Mac. Document a manual update path and test signature rejection if adding automatic updates.
- [ ] Q4 — Run a release candidate through P2, T4, W3, W4 and U4. Publish the qualification record in the repo with known limitations. Block release on data exposure, lost recovery, stranded windows or unexplained writes. Resolve every required P3 row and run `scripts/check`.
- [ ] Q5 — Prepare Swift install, configuration, controls, privacy, troubleshooting and recovery guides. Verify all links and commands against the candidate. Coordinate website, release notes and downloads at approved release time. Preserve access to Rust recovery instructions.
- [ ] Q6 — After release approval, publish verified artifacts and checksums, smoke-test the downloaded build and verify rollback instructions. Track incoming regressions with synthetic reproductions and rerun affected release checks for patches.

## Deferred candidates

- [ ] D1 — Revisit reference Labs features such as scratchpad, window overlay and Command-Tab replacement after core stability. For each accepted feature add an owner task, opt-in behavior, a disable path and recovery tests before enabling it.
- [ ] D2 — Send a window to another macOS Space with a shortcut. macOS has no public API for it. Private calls have stopped working in past releases. Holding the title bar while macOS switches Spaces moves the pointer and is not confirmed on macOS 27. Revisit when there is a simple and reliable way. Until then windows are dragged in Mission Control.
