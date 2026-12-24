# Security Policy

## Project Status

Spacegaucho is an experimental public preview without a guaranteed security maintenance window.

## Reporting A Vulnerability

Do not file a public issue for a suspected vulnerability or include private window/state data in a
report. Contact the repository owner privately; if GitHub private vulnerability reporting is enabled,
use the repository's **Security > Report a vulnerability** flow.

Include the affected revision, macOS version and architecture, impact, minimal reproduction, and any
suggested mitigation. Redact window titles, bundle IDs where sensitive, local paths beyond those
needed to explain the issue, and the contents of the preview’s `restore.json` and `settings.json`.

The maintainer will acknowledge the report, assess scope, and coordinate disclosure when practical.
No response-time guarantee applies while the project remains experimental.

## Scope

The Swift preview uses Accessibility to inspect and reposition selected windows. Its local menu can show abbreviated window titles. These stay in memory. Check screenshots for sensitive text before sharing. It resolves the private `_AXUIElementGetWindow` symbol for window identity and uses private window server calls to read [Spaces](docs/architecture.md#spaces). Settings can identify apps and displays. The [recovery journal](docs/architecture.md) contains process and window identifiers and frames. Do not include it in public reports. The Swift app has no updater, telemetry or control socket. For the earlier Rust application see its [security policy](https://github.com/elzoona/spacegaucho/blob/9f8bf59e64d0cfd6e1ffe7ca01aaa549c153b4fd/reference/rust/SECURITY.md).
