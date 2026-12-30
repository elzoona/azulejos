# Build, sign and test

For people who build Azulejos themselves. To install it, see the [README](../README.md#install). `scripts/build` only builds, into `.build/app`. `scripts/install` also puts the app into `/Applications`.

- [Keep Accessibility permission across rebuilds](#keep-accessibility-permission-across-rebuilds)
- [Test real windows](#test-real-windows)
- [Make a release](#make-a-release)

## Keep Accessibility permission across rebuilds

### Local certificate without full Xcode

For a local trial, use a self-signed code-signing identity named `Azulejos Local` in your login Keychain. Save only its uppercase 40-character certificate fingerprint in `~/.config/azulejos/signing-identity`. The build looks up this exact identity with `security find-identity -p codesigning` and checks the signed bundle against the fingerprint and app identifier. A missing or mismatched pin stops the build. An explicit `AZULEJOS_SIGNING_IDENTITY` override takes precedence. Certificates named `Azulejos Preview Local` or `Spacegaucho Preview Local` still work, and so do fingerprint files in `~/.config/azulejos-preview` or `~/.config/spacegaucho-preview`. Remove the fingerprint file to resume automatic Apple Development selection.

Run `scripts/build`. If macOS prompts, authorize codesign to use the new key in Keychain. No system-wide certificate trust change is required by the build script. This is for local experiments only. The certificate may be listed as untrusted and omitted from the valid-only identity list. Signatures alone do not establish that macOS will retain Accessibility access.

After restoring any active session, grant the signed app Accessibility access. Run `scripts/check-accessibility` before and after rebuilding with a code change. This launches a separate instance through macOS Launch Services, checks its own authorization without prompting, and exits without opening windows or starting a session. Exit status 0 means granted and 1 means denied. Only two granted results across distinct builds confirm retention. Compare the designated requirement from `codesign -dr - ".build/app/Azulejos.app"` across builds. A stable requirement should identify the app and certificate independently of the build hash.

### Apple Development

Install [Xcode](https://apps.apple.com/app/xcode/id497799835) and open **Xcode → Settings → Apple Accounts** (called **Accounts** in some versions). Sign in, select your team, then choose **Manage Certificates… → + → Apple Development**. A [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account) can be used for local testing. Keep the private key in your login keychain.

Run `security find-identity -v -p codesigning` to verify that Apple Development appears. Quit Azulejos after restoring windows, then run `scripts/build` again. The script selects a single valid Apple Development identity automatically. If prompted by Keychain, allow codesign to use your key. Grant Accessibility to the signed app once. Using the same identity and bundle ID should let macOS recognize subsequent builds. Test Windows remains ad hoc signed.

With multiple identities, set `AZULEJOS_SIGNING_IDENTITY` to the 40-character fingerprint printed for the intended identity before running the script. Without an identity the script warns and uses ad hoc signing for an unsigned or ad hoc app. It refuses to downgrade an existing certificate-signed app automatically. Set the variable to `-` to explicitly request ad hoc signing, which may require granting Accessibility again after changes.

## Test real windows

Use an isolated desktop with disposable windows. For the sample app, run `open ".build/app/Test Windows.app"`. It opens three windows, and `⌘N` adds one. Keep them open until you verify restoration.

1. Pause or quit every other window manager, including the installed Rust app, Spacegaucho. Confirm parked windows have been restored. Quit Rectangle in particular. The default shortcuts use the same keys, and macOS can give both apps a key without telling either.
2. Open Azulejos and turn off **Tile windows** in **Settings → General** right away. Allow it under Accessibility if needed. For repeated builds, see [signing](#keep-accessibility-permission-across-rebuilds).
3. In **Settings → Developer**, click **Include none**, then turn on two or three apps. The list shows how many windows of each will be tiled. Excluded apps are not read. **Include none** also turns off **Also tile apps that are opened later**.
4. Click **Preview** if windows changed since. The diagram shows where they will go. Open the Azulejos menu, choose a window and verify it comes forward without moving or resizing.
5. Confirm **Other window managers are off** and click **Start with these apps**. The windows of the listed apps are moved and resized now. If the set of included processes changed meanwhile, the list is shown again and needs another confirmation.
6. Float an app with the button of its window in the menu. It should appear in **Settings → Apps**. Nothing should come forward, and the menu should stay open. Click its title and check that it comes forward and the menu closes. Click a tile outside the menu, on another display if available, then reopen the menu. Only that tile should have a checkmark. Focus an excluded app and verify that the checkmark disappears.
7. Try several Spaces. Switch between them, drag a window to another one in Mission Control and play a video in fullscreen on one display. Each Space should keep its tiles, and nothing should move during a change.
8. Click **Stop and restore** and check that every window is back, also those on other Spaces once you go there. Then choose **Include all**.

Compare positions and sizes with the originals. Restoration accepts up to one point less height. If the original is taller than the current usable area, Azulejos also accepts a shorter window that reaches the maximum usable height within one point. It logs that adjustment and removes the saved original. See [restoration](architecture.md#restoration).

Then test an interruption, and compare with [what should happen](user-guide.md#restoring-windows). Keep the recovery file intact while any windows need restoration. See [recovery and limitations](architecture.md#recovery-and-limitations).

## Make a release

`scripts/dmg` builds the disk image and its checksum into `.build/dmg`, and publishes nothing. It signs ad hoc, also on a Mac with a certificate. Your installed app is not touched.

1. Change `VERSION` and merge that into `main`.
2. Tag that commit and push the tag, for example `git tag v0.1.0 && git push origin v0.1.0`. The tag must be `v` and the version.
3. The [release workflow](../.github/workflows/release.yml) runs the checks, builds the image, starts the app from it on macOS 15 and makes a draft release. If it fails, nothing is drafted.
4. Download the image from the draft in a browser, so that macOS treats it as a download. Install it, try it and edit the notes. Then publish the draft.
