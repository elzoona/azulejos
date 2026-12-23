# Spacegaucho

Spacegaucho Preview is a Swift 6 window manager for macOS 14 and later. It tiles the windows of the apps you include on every display and restores their original frames when you stop. It moves nothing until you confirm the list of apps. Each display has one fixed workspace, and no window is ever hidden.

## Try the simulation

Use the macOS Command Line Tools with Swift 6. From the repository root, run

```sh
scripts/build-preview
open ".build/preview/Spacegaucho Preview.app"
```

Click **Simulate** to see three synthetic windows. Switch between **Dwindle**, **Columns** and **Rows** or adjust the gap to see the layout change. No Accessibility permission is needed for simulation. Both locally signed apps stay in `.build/preview`. Quit both before rebuilding. The build script stops if either is running. Use `scripts/rebuild-and-open` to rebuild and open both. Leave its terminal open and press Ctrl-C to restore any tiled windows and quit both apps. Nothing is installed or restarted.

## Settings

The layout and gap are saved in `~/Library/Application Support/Spacegaucho Swift Preview/settings.json`, created on first launch. It holds:

| Key | Value |
| --- | --- |
| `version` | 1 |
| `layout` | `dwindle` (default), `columns` or `rows` |
| `gap` | 0 to 48 points |
| `newApps` | Whether apps you did not decide about are tiled. True by default |
| `included`, `excluded` | Bundle identifiers of the apps you turned on or off |

Files of earlier previews hold only the first three keys and still load. To edit it, quit the preview first. If the file is invalid, the preview logs an error, uses defaults and leaves the file unchanged. The Rust app's configuration is never read.

## Inspect a failure

Click **Log** beside **Accessibility…** or press **⇧⌘L**. Retry **Preview** and choose **Copy latest error**. Errors name the app when it is known. A failed Accessibility call includes its operation, attribute where applicable, symbolic error and numeric code. The window number is its position in that observation.

The Activity Log keeps the latest 200 events in memory, newest first. Use **Errors only**, select text, copy an individual entry, or choose **Copy all** for the complete history including hidden rows. **Clear** removes the history. Closing the log preserves entries until you quit. No log file is written.

## Keep Accessibility permission across rebuilds

### Local certificate without full Xcode

For a local trial, use a self-signed code-signing identity named `Spacegaucho Preview Local` in your login Keychain. Save only its uppercase 40-character certificate fingerprint in `~/.config/spacegaucho-preview/signing-identity`. The build looks up this exact identity with `security find-identity -p codesigning` and checks the signed bundle against the fingerprint and preview identifier. A missing or mismatched pin stops the build. An explicit `SPACEGAUCHO_PREVIEW_IDENTITY` override takes precedence. Remove the fingerprint file to resume automatic Apple Development selection.

Run `scripts/build-preview`. If macOS prompts, authorize codesign to use the new key in Keychain. No system-wide certificate trust change is required by the build script. This is for local experiments only. The certificate may be listed as untrusted and omitted from the valid-only identity list. Signatures alone do not establish that macOS will retain Accessibility access.

After restoring any active session, grant the newly signed preview Accessibility access. Run `scripts/check-accessibility` before and after rebuilding with a code change. This launches a separate instance through macOS Launch Services, checks its own authorization without prompting, and exits without opening windows or starting a session. Exit status 0 means granted and 1 means denied. Only two granted results across distinct builds confirm retention. Compare the designated requirement from `codesign -dr - ".build/preview/Spacegaucho Preview.app"` across builds. A stable requirement should identify the app and certificate independently of the build hash.

### Apple Development

Install [Xcode](https://apps.apple.com/app/xcode/id497799835) and open **Xcode → Settings → Apple Accounts** (called **Accounts** in some versions). Sign in, select your team, then choose **Manage Certificates… → + → Apple Development**. A [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account) can be used for local testing. Keep the private key in your login keychain.

Run `security find-identity -v -p codesigning` to verify that Apple Development appears. Quit the preview after restoring windows, then run `scripts/build-preview` again. The script selects a single valid Apple Development identity automatically. If prompted by Keychain, allow codesign to use your key. Grant Accessibility to the newly signed preview once. Using the same identity and bundle ID should let macOS recognize subsequent builds. Test Windows remains ad hoc signed.

With multiple identities, set `SPACEGAUCHO_PREVIEW_IDENTITY` to the 40-character fingerprint printed for the intended identity before running the script. Without an identity the script warns and uses ad hoc signing for an unsigned or ad hoc preview. It refuses to downgrade an existing certificate-signed preview automatically. Set the variable to `-` to explicitly request ad hoc signing, which may require granting Accessibility again after changes.

## Test real windows

Start with a few everyday apps whose work is saved.

1. Pause or quit every other window manager, including the installed Spacegaucho. Confirm parked windows have been restored.
2. Click **Accessibility…** and allow **Spacegaucho Preview** in System Settings. Add the built app if needed. Reopen it if macOS requires it. For repeated builds, see [preview signing](#keep-accessibility-permission-across-rebuilds).
3. Click **Include none**, then turn on two or three apps. The list shows how many windows of each will be tiled. Apps that are turned off are never read or moved. **Include none** also turns off **Also tile apps that are opened later**.
4. Click **Preview** if windows changed since. The diagram shows where they will go.
5. Confirm **Other window managers are off** and click **Start automatic tiling**. The windows of the listed apps are moved and resized now. If the running apps changed meanwhile, the list is shown again and needs another confirmation.
6. Click **Stop and restore** and check that every window is back. Then include more apps.

To try it without everyday apps, run `open ".build/preview/Test Windows.app"`. It opens three disposable windows, and ⌘N adds one.

After an interruption, reopen the preview, reconnect displays, show minimized, hidden and fullscreen windows and choose **Restore originals**. If an app has exited, **Clear exited apps** removes its entries. If the recovery file is damaged or was written by a newer version, the preview says which, leaves the file unchanged and moves nothing. Keep the recovery file intact while any windows need restoration. See [recovery and limitations](docs/architecture.md).

## Automatic tiling and shortcuts

Tiling lasts until you stop or quit. New windows go beside the focused one. The manager responds to window, display and app changes and also checks every few seconds. When a window is minimized, hidden or in fullscreen, the others fill its space. It returns to its place when you show it. When a display is disconnected its tiles move to another one, and they return with it. Dialogs, panels and windows that cannot be resized are left alone. Tiling pauses while the Mac or its displays sleep and while the screen is locked.

You can turn apps on and off while tiling runs. Turning one off restores its windows. An app that does not answer keeps its place and is tried again, less and less often. If moving its windows fails three times in a row, they are restored and the app is left alone until you turn it off and on. Open **Log** for the reason. An app that needs more space than its tile gets it from the others.

If you turn off Accessibility access, tiling stops and the original frames stay saved. Allow access again and click **Restore originals**.

The following global shortcuts are active only during automatic tiling. If another app owns a shortcut, the manager releases the whole set and leaves automatic tiling off.

| Shortcut | Action |
| --- | --- |
| ⌃⌥⌘← / ⌃⌥⌘→ | Focus the previous or next tiled window, wrapping across apps and displays |
| ⌃⌥⌘Space | Switch between dwindle, columns and rows. This arranges all windows again |
| ⌃⌥⌘↑ / ⌃⌥⌘↓ | Increase or decrease the gap by 2 points, from 0 to 48 |
| ⌃⌥⌘Esc | Stop and restore original frames |

Minimized, hidden and fullscreen windows are not moved when you stop. Their original frames stay saved. Show them and click **Restore originals**. Some apps keep a window after you close it. Its frame stays saved too, so show it again, or quit the app and use **Clear exited apps**. Automatic tiling does not resume at launch.

## Workspaces and displays

Workspaces are macOS Spaces. Spacegaucho adds none of its own.

| In System Settings, Desktop & Dock, Mission Control | Result |
| --- | --- |
| **Displays have separate Spaces** on, the macOS default and recommended | Each display has its own Spaces and switches alone. A fullscreen video on one display leaves the others usable |
| **Displays have separate Spaces** off | A Space covers all displays and they switch together, like virtual desktops in GNOME. A fullscreen window on one display turns the others black. Log out and in again after changing it |

- **Moving a window to another Space:** drag it in Mission Control. There is no shortcut for this, because macOS offers no supported way for one app to move another app's window between Spaces.
- **Not finished:** arrangements are not kept for each Space yet. An app with windows on several Spaces can lose their places. Use one Space per display for now.

## Development

Run `scripts/test` for the Swift tests or `scripts/check --no-web` for formatting, build, tests and whitespace checks. The full `scripts/check` also checks the website using Bun. See the [contributor guide](AGENTS.md).

## Existing app

The [Rust and Rune app](reference/rust/README.md) is the earlier desktop implementation forked from [Spaceman](https://github.com/anomalyco/spaceman). Its build instructions and recovery procedures live in [reference/rust](reference/rust/). The website still describes that application. Its state and installation are independent of the Swift preview.

## License

[MIT](LICENSE). The [reference license](reference/rust/LICENSE) preserves the original copyright notice.
