# History

Azulejos began in December 2026 as a fork of [Spaceman](https://github.com/anomalyco/spaceman), the tiling window manager by Kit Langton and Anomaly, written in Rust with the Rune UI framework. The fork was first called Spacecowboy, then Spacegaucho. The Swift app kept that name until it became Azulejos on 2026-12-24. It added a mode with one workspace per display and commands to move a window between displays, because it was meant for a desk with several monitors.

Those changes raised the question of whether to keep the fork or start over. Rune's main strength is running on many platforms, which an app only for macOS does not need, and the goal was a window manager with its own direction. So on 2026-12-22 the project started again in Swift with AppKit and SwiftUI. The first piece was a small window tracker that had to pass one of Spaceman's own test cases: a Ghostty tab that changes its window ID and must keep its place.

What came from Spaceman is mostly knowledge. It had already found out how macOS and apps misbehave, and its regression cases were translated into Swift tests. Some features carried over as ideas:

- Tiles that stay in place when a native tab changes
- Dwindle and columns layouts, floats and the Fullscreen layout
- Original frames that are saved before anything moves, so that windows come back even after a crash

The rest follows a few choices made along the way:

- **It has to work and stay simple.** When a feature needs a hack, it is left to macOS and the limit is documented.
- **Several displays come first.** A window leaves its display only when you move it or the display is disconnected.
- **Workspaces are macOS Spaces.** Spaceman has numbered workspaces and parks hidden windows off screen. A version of that was modeled in Swift and dropped before it reached the app.
- **Keys and snapping feel like Rectangle.** Arrows move windows, HJKL moves focus and everything can be changed.

The Swift code is written with AI agents, OpenAI's Codex and Anthropic's Claude Code, both run through T3 Code. Codex built the tracker and the first preview. Claude Code has done most of the work since. A person sets the direction, makes the product decisions and tests with real windows. What those tests teach is recorded in [macOS behavior](macos-behavior.md), and the reasons for each choice in [design](design.md).

The Rust fork is no longer part of this repository. On 2026-12-24 it was also removed from the Git history, which now begins with the Swift app. Its settings, recovery state and installation are separate from those of the Swift app.
