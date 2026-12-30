# Settings file

Azulejos saves all settings in `~/.config/azulejos/settings.json`. It creates the file on the first launch. You need this page only if you want to edit or back up the file yourself. Everything else is in the [user guide](user-guide.md#settings).

## Edit the file

1. Change the file in any editor and save it. **Settings → Layout → Settings file** shows it in Finder.
2. Choose **Reload Settings** in the menu, or press `⌃⌥⌘R` while tiling is on.

This has the same effect as making the changes in the settings window. Windows of apps that you ignore now get their original size and position back. A new float rule changes the open windows once, also one in `tiledWindows`. A key that you removed has its default. Reloading a file without changes moves nothing.

**Reload before you change anything in Azulejos.** It reads the file only when it opens and when you reload. A change in the settings window, in the menu or by a layout or gap shortcut writes the whole file.

- If you edited the file and did not reload it, Azulejos leaves it as it is. The log and **Settings → Layout → Settings file** say so. Changes you make in Azulejos then work but are not saved, and the file replaces them once you reload.
- Reloading never writes the file. A change that is still waiting when you reload, such as a layout shortcut, is dropped.

### If the file is broken or missing

| File | What a reload does |
| --- | --- |
| Invalid or unreadable | Keeps the current settings, goes on tiling and leaves the file as it is. The log says what is wrong, with the line if it is not JSON, and **Settings → Layout → Settings file** shows a warning. Until you repair the file and reload, changes you make in Azulejos work but are not saved. The repaired file then replaces them |
| Missing | Keeps the current settings, so apps you ignore stay ignored. The next change saves them in a new file |

If the file is already invalid when Azulejos opens, tiling stays off, so that it does not move apps you ignore. It can still restore saved windows. Tiling starts once you repair the file and reload. If you delete the file instead, a reload uses the defaults.

Some mistakes cost only their own entry, and the log names each one: a shortcut that cannot be read, an entry of `mainApps` that is no whole number from 50 to 90, a wrong `menuWindows` or `whenQuitting`, and an unknown word in `tiledWindows`.

## Keys

Apps are named by their bundle identifier, such as `org.mozilla.firefox`. Displays are named by the UUID that macOS gives them.

| Key | Value |
| --- | --- |
| `version` | 1 |
| `layout` | The default layout: `dwindle`, `columns`, `rows`, [`main`](user-guide.md#main), [`stacked`](user-guide.md#stacked) or [`fullscreen`](user-guide.md#fullscreen). Displays without one of their own use it, also those you connect later |
| `layouts` | The layout of each display you chose one for. It is kept while a display is disconnected |
| `beforeFullscreen` | The layout that `⌃⌥↩︎` goes back to, for each display with the [`fullscreen`](user-guide.md#fullscreen) layout. The one for the default layout is under `default` |
| `gap` | 0 to 48 points between tiles and around the edges, default 8 |
| `newApps` | Whether apps you did not decide about are tiled. True by default. If false, they are [ignored](user-guide.md#apps) |
| `included`, `excluded` | The apps you decided to manage or to ignore |
| `floating` | All apps that [float](user-guide.md#floats). If the key is missing, those are Calculator, Digital Color Meter, Stickies and System Settings |
| `knownFloats` | The apps that floated by default when the file was saved, see [below](#default-floats) |
| `tiledWindows` | The [windows that float by default](user-guide.md#floats) and that you tile instead: `finderCopy`, `appUpdate` or both. If the key is missing, all of them float |
| `shortcuts` | The shortcuts you changed, such as `"float": "control+option+k"`. Empty text turns one off |
| `menuWindows` | What the [menu](user-guide.md#menu-bar) shows of your windows: `floats`, `names` or `hidden`. If the key is missing or wrong, it is `floats` |
| `whenQuitting` | What happens to your windows [when you quit](../README.md#when-you-quit): `restore` or `leave`. If the key is missing or wrong, it is `restore` |
| `mainApps` | The [main apps](user-guide.md#main-apps) with their percent, such as `"org.mozilla.firefox": 75` |

### Default floats

To tile an app that floats by default, remove it from `floating` and leave it in `knownFloats`.

A later version can add an app that floats by default. Azulejos sees that it is not in `knownFloats` and adds it to both lists when it starts, unless the app is in `included` or `excluded`. If `knownFloats` is missing, it counts as Calculator, Digital Color Meter and Stickies.

## Back up the settings

Back up only `settings.json`. The other files in the folder belong to this Mac and change while you work. **Never put back an old copy of `restore.json`.** It has the original positions of windows that are tiled now, and they would be lost.

With [chezmoi](https://www.chezmoi.io), run `chezmoi add ~/.config/azulejos/settings.json`. If the file is a link, Azulejos writes to its target and keeps the link. After you apply a changed file, choose [Reload Settings](#edit-the-file). Until then Azulejos saves no changes of its own. The keys in `layouts` name displays, so those of another Mac have no effect.

## Other files

These are in the same folder.

- `restore.json` has the original sizes and positions of tiled windows, see [restoring windows](user-guide.md#restoring-windows).
- `places.json` remembers where windows belong [after a restart](user-guide.md#after-a-restart). It has bundle identifiers, UUIDs of displays and desktops, sizes and positions, and no window titles or document paths. To forget all places, quit Azulejos and delete the file. If it is damaged or from a newer version, Azulejos logs an error, starts without it and leaves it unchanged.

## Earlier versions

- Files of earlier versions lack some of the keys and still load.
- Before you go back to an older version, choose a layout it knows for every display and as the default. It treats a file with an unknown layout as invalid. `main` came first, then `stacked`, and `fullscreen` on 2026-12-26.
- Until 2026-12-26 Fullscreen was a switch beside the layout. The update turns it off everywhere.
- Earlier previews kept their files in Application Support, in `Azulejos Swift Preview` or `Spacegaucho Swift Preview`. They are moved on the first launch of this one.
- The configuration of the Rust app is never read.
