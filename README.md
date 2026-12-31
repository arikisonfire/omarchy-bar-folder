# Bar Folder

![Bar Folder](preview.png)

**A simple menu bar folder for your Omarchy bar icons and plugins.**

Every plugin you install wants its own icon in the bar, and sooner or later the bar gets too cluttered. Bar Folder puts one folder icon on the bar and keeps the others inside it. Drag an icon onto the folder to tuck it away, and drag it back out whenever you want it on the bar again.

![Demo: dragging icons into Bar Folder and back out to the bar](docs/demo.gif)

[Watch the demo in full quality (MP4)](docs/demo.mp4)

## Features

- **Drag icons in.** Drag an icon from the bar and drop it on the folder icon. A few work only on the bar and [stay there](#what-stays-on-the-bar).
- **Drag tiles back out.** Drag a tile out of the folder and drop it on the bar, right where the insertion marker shows. Drop it anywhere else outside the folder and it goes back next to the folder icon.
- **Reorder** tiles by dragging: drop a tile on another one and it takes that place. A marker shows where it lands.
- **Plugins keep working.** A left-click on a tile opens that plugin's own panel. Right-click, middle-click and scrolling are forwarded to the plugin, so scrolling over Sound still changes the volume.
- **Services and panels come along.** A plugin's background service, such as that of a blue-light filter, and its own panel or overlay run while the plugin lives in the folder, and go back to the shell when you drag it out.
- **Keyboard friendly.** Arrow keys or `h` `j` `k` `l` move between tiles, `Enter` opens one, `Esc` closes the folder.
- **Built-in Notifications tile.** Click to toggle Do Not Disturb, right-click to show recent notifications again.
- **Settings travel along.** Inline settings of a widget, such as `showPercentage` on Power, are kept while it lives in the folder and restored when you drag it out.
- **Every tile shows the widget's own icon:** its glyph, its text (a clock's, say), its drawn logo, or a picture of its bar button, always in the folder's colors so it stays readable with light and dark themes.
- **Widgets that sit on the bar more than once** (one tray widget per tray app, say) move one at a time: only the icon you drag goes into the folder, and the folder takes as many of them as you like.
- **Several monitors.** The folder is on the bar of every monitor, and a hotkey opens it on the one you are using.
- **Follows your Omarchy theme.**

| First run | The folder |
| --- | --- |
| ![First-run prompt](docs/02-first-run.png) | ![Folder with tiles](docs/05-folder-tiles.png) |

| Drag an icon into the folder | Drag a tile back out to the bar |
| --- | --- |
| ![Dragging the Clockwork icon onto the folder](docs/04-drag-into-folder.png) | ![Dragging the Weather tile out to the bar](docs/07-drag-out-of-folder.png) |

| Opening a plugin from the folder |
| --- |
| ![The Sound panel opened from its tile](docs/06-sound-from-folder.png) |

## Requirements

- Omarchy with the Quickshell-based shell (Omarchy Quattro), tested with Omarchy 4.6.2
- `jq` and util-linux (`flock`, `setsid`), which Omarchy ships by default

No sudo, no network access and no extra packages. See [SECURITY.md](SECURITY.md) for what Bar Folder reads and writes.

## Install

```sh
omarchy plugin add https://github.com/arikisonfire/omarchy-bar-folder.git --enable
```

The folder icon appears in the right section of the bar.

### First run

Nothing on your bar changes on its own. The first time you open the folder, it asks whether it should move the default icons in:

**Bluetooth · Wi-Fi · Sound · Display · Notifications**

- **Move into folder** moves those icons from the bar into the folder.
- **Start empty** leaves the bar as it is. Drag icons in whenever you like.

## Usage

| Action | Result |
| --- | --- |
| Click the folder icon | Open or close the folder |
| Drag a bar icon onto the folder icon | Move it into the folder |
| Drag a tile onto the bar | Move it back to the bar at that position |
| Drag a tile anywhere outside the folder | Move it back to the bar, next to the folder icon |
| Drag a tile onto another tile | Move it to that place (a marker shows where) |
| Left-click a tile | Open that plugin's panel |
| Right- or middle-click, scroll on a tile | Forwarded to the plugin |
| Drag the folder icon off the bar | Put every icon inside back on the bar, where the folder was |

Some widgets hide themselves on the bar while they have nothing to show, as a night light may by day. Inside the folder their tile is always there. When you drag one out while it hides itself, the folder closes and a notification says that the icon is on the bar.

## What stays on the bar

Some icons need something the Omarchy shell gives only to widgets on the bar:

- **Media** and **Omarchy update**, menus by other authors, and clones of the lock screen or the password prompt do not work inside the folder. When you drop one on it, the icon stays on the bar and a notification says why. If you moved one in with an earlier version, its tile says *Only on the bar*: drag it out again.
- **Custom modules**, bar entries with a `type`, `exec` or `source` of their own, have no plugin behind them that the folder could load. It takes no notice of them.
- **Indicators** is several icons in one, and its tile stands for one of them only. The ones for Do Not Disturb, night light, stay awake and remote sessions do nothing in there, so leave it on the bar.

These work in the folder, with one thing missing:

| Widget | Missing in the folder |
| --- | --- |
| Power | The battery history |
| Agents | Local models |
| Sound | The highlight on the app that the media keys control |

A plugin by another author may draw an icon that is not one of Omarchy's buttons. If it has no panel to open either, its tile has nothing to click ([For plugin authors](#for-plugin-authors)).

## Configuration

Bar Folder stores everything in its own entry in `~/.config/omarchy/shell.json`. Drag and drop keeps this entry up to date, but you can also edit it by hand:

```json
{
  "id": "io.github.arikisonfire.bar-folder",
  "widgets": ["omarchy.bluetooth", "omarchy.network", "omarchy.audio", "omarchy.monitor", "builtin.notifications"],
  "labels": { "omarchy.network": "Wi-Fi" },
  "icons": { "some.plugin": "󰔛" },
  "columns": 2,
  "icon": "󰉖",
  "iconOpen": "󰷏"
}
```

| Key | Meaning |
| --- | --- |
| `widgets` | Widget ids inside the folder, in tile order. Another instance of a widget that is already inside is an object like a bar entry: `{"id": "<id>", <its settings>}` |
| `labels` | Optional tile titles per widget id |
| `icons` | Optional glyph for a widget that draws neither a glyph nor its own logo on the bar |
| `columns` | Number of tile columns, 1 to 4 (default 2) |
| `icon`, `iconOpen` | Glyphs for the folder icon when closed and open |
| `widgetSettings` | Inline settings of widgets inside the folder (managed automatically) |

## Keybindings (optional)

Widgets inside the folder are no longer on the bar, so `omarchy-shell shell toggle <id>` cannot find them. Toggle them through Bar Folder instead:

```sh
omarchy-shell io.github.arikisonfire.bar-folder toggle                        # open or close the folder
omarchy-shell io.github.arikisonfire.bar-folder toggleWidget omarchy.monitor  # a widget's own panel
```

For example, in `~/.config/hypr/bindings.lua`:

```lua
hl.unbind("SUPER + CTRL + D")
o.bind("SUPER + CTRL + D", "Display", "omarchy-shell io.github.arikisonfire.bar-folder toggleWidget omarchy.monitor")
```

With several monitors this follows the same rule as Omarchy's own panels: it closes what is open, else it opens on the monitor with the focus.

## Update

```sh
omarchy plugin update io.github.arikisonfire.bar-folder
omarchy restart shell
```

The restart loads the new version. Without it, the running shell keeps the old one until your next login.

## Uninstall

Put every icon back on the bar first, otherwise they disappear together with the folder:

```sh
~/.config/omarchy/plugins/io.github.arikisonfire.bar-folder/layout.sh release-all
omarchy plugin remove io.github.arikisonfire.bar-folder
```

Dragging the folder icon off the bar puts them back too. If you already removed the plugin, add the icons back with `omarchy bar put <id>`. Uninstalling does not delete [recovery copies](#recovery).

## Recovery

Before the bar removes the folder, Bar Folder saves its whole entry, including tile order, settings, labels and icons. If it cannot write and read back a private copy, it cancels the drag. Moving the folder along the bar normally leaves only an empty file. After a removal the copy stays, even if all the widgets came back: the bar has no place for folder-only settings or the built-in Notifications tile.

The copies are `entry-*.json` in `~/.local/state/omarchy/bar-folder/` (or `$XDG_STATE_HOME/omarchy/bar-folder/`). The directory must belong to you and have mode `0700`. Ignore empty files: they are reserved for a drag. Treat nonempty files as private. They are not encrypted, and they stay until you delete them.

If the icons did not come back, wait for the removal to finish and check your bar first. Back up `~/.config/omarchy/shell.json` privately before editing it. In a local editor, insert the matching nonempty JSON object as **one entry** in the desired `bar.layout` section, not as the whole file. Do not add a second folder or duplicate widgets already restored to the bar. Save, run `omarchy restart shell` and check the folder. Delete old copies you no longer need.

## Troubleshooting

If a layout change fails, check the notification and your user journal. If the folder itself has left the bar, see [Recovery](#recovery) first.

```sh
journalctl --user -t bar-folder
```

## For plugin authors

A tile shows and drives the button your widget draws on the bar. Buttons built from Omarchy's `BarIconButton` or `WidgetButton` work without any changes. For a widget with its own items, the tile looks for the first visible item that offers:

- `function triggerPress(button)`: called with `Qt.LeftButton`, `Qt.RightButton` or `Qt.MiddleButton` when the tile is clicked
- `wheelMoved(delta)` (optional): scrolling over the tile
- `iconComponent` (optional): a `Component` that draws the icon; otherwise the tile shows a picture of the item
- `tooltipText` (optional): its first line becomes the tile's subtitle

Without such an item, a click on the tile calls the widget's `togglePanel()`, `toggle()`, or `open()` and `close()`, else it opens or closes your plugin's own panel or overlay. A plain `MouseArea` cannot be pressed from the tile.

Inside the folder, `bar` and `bar.shell` answer as they do on the bar. `serviceFor`, `summon`, `hide`, `toggle`, `isPluginOpen` and `updateEntryInline` work for your own plugin id, and your service and your panel get the same properties the shell sets.

A widget may also set `tileTitle` (a string) to name its tile, for example after the app it shows. Draw icons with `bar.barForeground`: inside the folder it is the tile's text color.

## Tests

```sh
tests/test-layout.sh             # layout changes and saved settings, against copies of shell.json
tests/test-resolve-widgets.sh    # which widgets may load
node tests/test-folder-model.js  # every widget keeps to its own settings
tests/test-scope.sh              # hosted services, panels and widgets (Quickshell)
tests/test-keep.sh               # recovery at pointer release (Quickshell on Wayland)
```

Run the tests from a separate checkout, not the live plugins directory. The first two tests run in a temporary directory and record command arguments to check that no widget setting shows up there. The Quickshell tests start a separate instance with disposable data.

- The layout test saves settings while tiles move or go back to the bar, at the same time as a drag too, and checks that every save lands in its own tile or not at all, and that no tile ever ends up twice. It also checks that a change that could not be written counts as failed, and what the notifications and the journal say.
- The widget loading test checks which plugins load, for plugin folders and the folder's widget list too, which of their parts the folder runs, which widgets stay on the bar, and that a lookup that failed gives no answer.
- The third test needs Node.js. It changes the folder's widget list under the widgets inside, the way a reorder, a tile dragged out or a slow widget lookup does, and checks that each widget still reads only its own settings and saves only into its own tile, one save at a time. It also covers where a drop counts, which of several equal icons is meant, which monitor's folder a hotkey means, and what a plugin inside may ask the shell for.

## How it works

- Widgets inside the folder are loaded from their own entry points, invisible and zero-width underneath the folder icon. Their panels open right below the folder, just as they would from the bar.
- The Omarchy bar has no drag-and-drop API for plugins. Bar Folder watches the bar's own drag state and pointer to notice when an icon is released over the folder. A drag that is cancelled moves nothing. A future Omarchy update may change these internals. If dragging into the folder stops working, please open an issue.
- Moving widgets rewrites `bar.layout` in `shell.json` with Omarchy's own `omarchy-shell-config` helper: the new file is written next to `shell.json` and renamed over it, so a change lands completely or not at all. On Omarchy 4.6 a linked `shell.json` stays linked, as with Omarchy's own commands. It only runs after you drag something or confirm the first-run prompt, or when a widget inside the folder saves its settings, and it works in every bar section.
- Every change Bar Folder makes goes through that helper script, one at a time under one lock, and changes the file as it is at that moment, never from an older copy. When a widget inside the folder saves a setting, only that widget's own tile changes, and only while the tile is still in the folder with the settings the widget started from. A save whose tile has gone back to the bar, or whose settings something else changed meanwhile, is left out, and the widget takes what `shell.json` holds. So a save can never bring a tile back into the folder that you just dragged out. Until `shell.json` shows a save, the widget keeps what it saved.
- The shell keeps its own copy of `shell.json` and writes that copy back whole when a widget on the bar saves a setting, or when `omarchy bar put`, `move` or `set` changes the bar. A change that a helper wrote a moment earlier, before the shell read the file again, can be undone by that, be it one of Bar Folder's or one of Omarchy's own file-based commands such as `omarchy bar position`. That is how Omarchy works today. Bar Folder itself never writes from that copy.
- A tile stands for the widget's bar button. It shows the glyph or text the widget draws, its drawn logo, the `icons` setting, or a picture of the button, in that order. Widgets in the folder draw their icons in the tile's colors.
- `omarchy plugin list` shows third-party plugins that live in the folder as disabled, because they are no longer in the bar layout. They keep working.
- The shell runs a plugin's service, and loads its own panel or overlay, only while that plugin is on the bar. For plugins inside the folder, Bar Folder's own service does that instead, once no matter how many bars you have, and only for that plugin. As soon as the plugin is back on the bar, the shell takes over again. When the shell loads its plugins anew, after an update of one of them say, these parts start anew too, also those marked `keepLoaded`. Clones of the lock screen and of polkit are never run by Bar Folder.
- A widget inside the folder may ask the shell for what it could ask for on the bar, no more. A plugin by another author can open, close and save only itself. Omarchy's own widgets can open other plugins, and a clone of one what its original opens.
- Plugins inside the folder share the folder's part of the shell, much like widgets on the bar share the bar. Only put plugins in the folder that you would also trust on your bar.
- Tile subtitles show the first line of a plugin's tooltip, so long or multi-line tooltips never overflow a tile.
- Each tile keeps its own entry in the folder's `widgets` list, the way the bar keeps its own widgets: under a key that stays while tiles move and settings change, never by position. A widget inside the folder reads and saves only that entry, even while the list changes underneath it, and once its tile has left the folder, its saves are dropped. When you drag a tile, the helper script gets that entry along and moves it only if it is still in place, so it never moves another one.
- Widgets are resolved the same way the shell resolves plugins: manifests are validated, entry points must stay inside their plugin directory, third-party plugins cannot take over `omarchy.*` or other first-party ids, and a clone (as `omarchy plugin clone` makes it) only replaces a built-in, and only while that clone is enabled. A plugin that names another plugin as its source never takes over that plugin's tile or its settings. Tile titles are rendered as plain text.
- The folder looks its widgets up again when `shell.json` changes. While it cannot tell which plugins may load, because `shell.json` is broken at that moment say, it keeps what it knew, loads nothing new and asks again.
- When you drag the folder icon off the bar, the helper script waits until the bar has dropped it and then puts the widgets inside where it was, with their settings. These are two separate changes. The second uses the [recovery copy](#recovery), not a size-limited environment variable.
- No setting of a widget goes on a command line, which other local accounts could read in the process list. The ids of widgets and their places on the bar and in the folder do. The settings of a widget you drag in, out or around reach the helper script in its environment, and the settings a widget inside the folder saves reach it on its standard input. The folder's widget list reaches `resolve-widgets.sh` in its environment, and `shell.json` and the plugin manifests reach `jq` on its standard input. When a widget in the folder opens another plugin's panel, such as the network widget opening the Wi-Fi share card, the call goes to the shell's IPC inside the shell, the way `omarchy-shell` delivers it, so its details never appear in a process list.

## License

[MIT](LICENSE)
