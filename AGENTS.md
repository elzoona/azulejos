# Working on Azulejos

Build the macOS window manager in Swift 6 at the repository root. Target macOS 15 or later. The Swift app and the installed Rust/Rune app have separate builds, identities and recovery state. Keep the Swift package independent of Cargo, Rune and the Rust app.

## Start here

1. Read [the roadmap](docs/roadmap.md), [architecture](docs/architecture.md), [macOS behavior](docs/macos-behavior.md), [README](README.md) and [user guide](docs/user-guide.md). Check `git status --short` and inspect relevant staged, unstaged and untracked work. Preserve unrelated edits. The checkout may be ahead of the docs.
2. Follow the user's scope. For open-ended development, pick the first ready unchecked roadmap item. Check its prerequisites, existing tests and current behavior before writing code. If it is already implemented, verify it and update its evidence.
3. Reproduce a bug with a deterministic test or write a scenario for the new behavior. Implement the smallest complete change, including failure handling.
4. Update the README, the other docs, the website and the roadmap in the same change. See [what to write down](#what-to-write-down).
5. Report what changed, commands and results, skipped checks and remaining risks. Leave a next task ID and any blocker in the roadmap for unfinished work.

## Where changes belong

| Location | Responsibility |
| --- | --- |
| `Sources/AzulejosCore/WindowTracker.swift` | Atomic observations, process identity, logical slots and tab replacement |
| `Sources/AzulejosCore/{LayoutTree,Tiling,Arrangement,Opening}.swift` | Split trees, display geometry, placement and focus intent |
| `Sources/AzulejosCore/{Automatic,ObservationSchedule}.swift` | One pass over all apps, their failures and when to read them |
| `Sources/AzulejosCore/{Command,CarryOut,Editing,Floating,FloatRule,Gesture,Shortcut}.swift` | What the user asks for by key, menu or pointer, floats and the shortcut model |
| `Sources/AzulejosCore/{Departed,SavedPlaces}.swift` | Places that wait for an app to return, and their file |
| `Sources/AzulejosCore/{Recovery,FileJournal,EarlierFolder}.swift` | Move coordination, backend and journal interfaces, durable file adapter, files of earlier previews |
| `Sources/Azulejos/` | AppKit lifecycle, SwiftUI, manager, Accessibility (AX) and global shortcuts |
| `Tests/AzulejosCoreTests/`, `Tests/Fixtures/` | Swift Testing scenarios, fakes and synthetic replays |
| `site/` | The website, plain HTML and CSS without a build. `tile.svg` is also the app icon |
| `Tools/TestWindows.swift`, `scripts/build` | Disposable test app and local app bundles |

The Rust fork of Spaceman is kept as a reference outside this repository, in `~/git/spaceman` on the development Mac. It is not on GitHub. Links in the docs go to [Spaceman at the commit it was forked from](https://github.com/anomalyco/spaceman/tree/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc), which lacks the changes of the fork. Use its reported regressions in `src/app/tests/reported/` to understand edge cases. Translate inputs and expected outcomes into independent Swift tests. Do not change the reference unless asked. For Rust changes, read `~/git/spaceman/AGENTS.md` and run `scripts/check` there. Builds here must never install or restart that app.

## What to write down

**The README must never be out of sync with the intended behavior.** This is very important, and it also holds for the [user guide](docs/user-guide.md) and the page about the [settings file](docs/settings-file.md). A change to what the user sees is not done until these pages say the same as the app: features, shortcuts, labels, defaults, limits and installation steps. Look for text that the change makes wrong, not only for a place to add something. If you find that a page and the app differ, find out which one is intended and correct the other in the same change. Ask if that is unclear, and never leave the difference.

A commit message, code comment or chat reply is not enough for anything in this table. Correct or remove text that the change makes wrong.

| What | Where |
| --- | --- |
| A feature, setting, shortcut or default that is added, changed or removed | [User guide](docs/user-guide.md) for how to use it, [settings file](docs/settings-file.md) for a key in `settings.json`, [README](README.md) as described below, [architecture](docs/architecture.md) for how it works and the [website](site/index.html) as described below. Update its row in [compatibility](docs/compatibility.md) if it has one |
| A quirk of macOS, an app or a tool that the code must allow for | [macOS behavior](docs/macos-behavior.md), even if you find no fix. Say how it is known and what the code does about it |
| Another finding that would save the next person time, such as a measurement, the cause of a bug or an approach that failed | The section it concerns in [architecture](docs/architecture.md), or its item in the [roadmap](docs/roadmap.md) if it is still open |
| A decision worth keeping | [Design](docs/design.md). A few sentences with the date, the choice, the reason and what was dropped |

**README.** It is for people who download the app and never build it. Keep it short and in plain words: what Azulejos does, how to install it and what one needs every day, above all what happens to their windows. Every layout and every default shortcut belongs there. Other details go to the user guide or, for people who build the app, to [build, sign and test](docs/building.md). Keep the heading **Download**, because published releases and the website link to it.

**Decisions.** Not every decision needs an entry. Outline one when it changes what the user sees, rules out an approach that someone would try again, sets a limit or default that looks arbitrary, or would be costly to reverse. Leave out names, routine refactors and anything the code or its tests already make plain.

**Website.** `site/` is a short introduction, not a second manual. Every layout belongs in its text, description and layout demo. For other features, update what the page already covers and add a section only for something a new user would choose the app for. Fixes and internal changes stay out. Keep shortcuts and labels the same as in the app. If a change makes a screenshot wrong, replace it as described in [macOS behavior](docs/macos-behavior.md#permission-signing-and-launching), or report that it is outdated. Open the page locally and try the demo in a narrow and a wide window. A push to `main` that changes `site/` publishes it through the `Publish website` workflow, so merge only what may go live.

## Window safety

- Keep core decisions deterministic. Supply observations, time and outcomes as values. Inject backends and journals. Keep AppKit and SwiftUI on the main actor and synchronous AX work off the main thread. Native handles stay on their owning threads, outside persisted state. Callbacks request a fresh observation.
- Logical slots own layout, workspace, order and focus intent. A native tab can change physical IDs. Preserve ambiguous slots for a bounded settle period. Accept a batch atomically. Only repeated complete observations prove absence. Timeouts, omitted apps and incomplete lists never count as closure. Handle confirmed process exit separately.
- Revalidate identity, displays and frames before writes. Save originals durably before moving or parking. Preserve the first original across reflows. Confirm effects by readback. On pause, quit or failure prioritize restoration. Retire restored entries only after confirmation and successful persistence. Block new moves on unresolved recovery. Never discard a journal to unblock a test.
- Any change to moves, recovery or commands extends the [invariants](docs/architecture.md#invariants) in `Truth.swift` or their stories in `InvariantTests.swift`.
- Preserve state paths and schemas until migration and recovery tests cover the change. Never use installed app state for development. Window titles may appear in the local UI to help users identify windows. Keep titles in memory only. Never expose window titles, document paths or native handles in logs, diagnostics, fixtures, snapshots, persisted state or control responses. Never display document paths or native handles in the UI. Keep telemetry and networking out of the core. Never require disabling SIP.

## Verification

Run from the root on macOS with Swift 6 Command Line Tools.

| Command | Coverage |
| --- | --- |
| `scripts/test --filter ghosttyReplayPreservesSlot` | Example focused regression |
| `scripts/test` | Swift suite, optimized, with the Command Line Tools macro workaround |
| `AZULEJOS_STRESS=1 scripts/test` | All [random sessions](docs/architecture.md#random-sessions) with more seeds. After changes to layouts, commands, moves or recovery |
| `scripts/check` | Before merge. Strict formatting, build, Swift tests and staged/unstaged whitespace checks |
| `scripts/build` | Builds locally signed bundles in `.build/app` without installing them |
| `scripts/dmg` | Packs an ad hoc signed build into `.build/dmg`. After changes to packaging. A `v*` tag makes a [draft release](docs/building.md#make-a-release), so push one only when the user asks |
| `scripts/install` | Builds and replaces `/Applications/Azulejos.app`. Only when the user asks |

CI runs `scripts/check` on macOS 15, 26 and 27, then packages the app and starts it once without Accessibility access. If a pull request changes only `docs/`, `site/` or Markdown files at the root, the same checks pass without a build. `site/tile.svg` counts as code, because the app icon is made from it. A passing unit suite does not establish live AX behavior. For [live testing](docs/building.md#test-real-windows), use isolated state and disposable windows only. First confirm other managers are disabled and parked windows restored. Restore and verify originals before closing test windows. Never run the gauntlet or disable Dock shortcuts on an active desk Mac.
