# Security

## Reporting a vulnerability

Please report security problems privately through GitHub: open the **Security** tab of this repository and choose **Report a vulnerability**. If that button is missing, open an issue that only says you found a security problem, without details, and you will get a way to send them privately.

## What Bar Folder does

- It runs inside the Omarchy shell with your user's rights. It needs no sudo and makes no network connections.
- It starts these processes: its helper scripts `layout.sh` and `resolve-widgets.sh` (`layout.sh` through `sh` or `setsid`), the tools those use (Omarchy's `omarchy-shell-config`, `jq`, `flock`, `find`, `logger` for your user journal, and other standard tools), and `notify-send` when a change fails or an icon you drag out hides itself on the bar. `omarchy-shell` is started only for a call the shell cannot take within its own process, as before Omarchy 4.5.
- It reads plugin manifests from `~/.config/omarchy/plugins` and from the Omarchy installation, and loads only widgets the shell itself would load (see "How it works" in the README). While it cannot tell which those are, because `shell.json` is broken or Omarchy's own plugins cannot be read, it loads nothing new.
- For a third-party plugin inside the folder it also runs that plugin's service and its panel or overlay, inside the shell, as the shell does for a plugin on the bar. Clones of the lock screen and of polkit are never run this way.
- A widget, service or panel inside the folder gets the same limited access to the shell as on the bar: a plugin by another author can open, close and save only itself, and finds only its own service. Bar Folder does not hand its own access to the shell on to it. That keeps plugins in order, but it is no sandbox (see Trust).
- Hosted services and panels get a per-plugin API. The identity used for lookups, calls and saves stays with the host. A widget's original tile key and plugin identity stay fixed for its lifetime. The bar configuration shown through these APIs omits the contents of the folder and adds only that plugin's own tiles.
- It changes `~/.config/omarchy/shell.json` through Omarchy's `omarchy-shell-config` helper, after a drag, first-run setup or a settings save. Each change goes to a temporary file next to `shell.json` that is then renamed over it.
- Each layout change by `layout.sh` runs under one lock, on the file as it is at that moment, never from an older copy. A widget inside the folder can only change the settings of its own tile, and only while that tile is still in the folder with the settings the widget started from; a save that no longer applies is left out. A settings key named `id` never turns a tile into another widget.
- Each folder reserves an empty file (mode `0600`) under `${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/bar-folder/` (mode `0700`). On release it writes and verifies the whole entry before removal. A move clears the file; a removal leaves it for recovery even if the helper cannot run. Nonempty copies contain private settings in plain text and remain until you delete them, including after uninstall. See [Recovery](README.md#recovery).
- No setting of a widget goes on a command line, which other local accounts could read in the process list. The ids of the plugins you move do appear there, with their places on the bar and in the folder, and so does the text of a notification, which names one plugin at most, by its id or its published name, never by a title you gave its tile. Everything else travels like this:
  - the settings of a widget you drag into, out of or within the folder reach `layout.sh` in its environment (at most about 1 MB), and `jq` through a pipe;
  - the id of the bar entry next to which you drop a tile, which can be any text for a module of your own, reaches `layout.sh` in its environment, and `jq` through a pipe;
  - the settings a widget inside the folder saves reach `layout.sh` on its standard input (at most 1 MiB), and `jq` through a pipe;
  - the folder's widget list reaches `resolve-widgets.sh` in its environment, and `shell.json` and the plugin manifests reach `jq` on its standard input;
  - when a widget in the folder opens another plugin's panel, such as the network widget opening the Wi-Fi share card with the network's name, the call goes to the shell's IPC inside the shell, the way `omarchy-shell` delivers it. No process is started for it. On Omarchy versions before 4.5, which lack that path, the call goes through `omarchy-shell` without those details;
  - when you drag the folder icon off the bar, `layout.sh` gets a random file name, not the entry. It checks the recovery directory and file and pipes the entry to `jq`.
- A plugin that names another plugin as its source (`omarchy.clonedFrom`) only stands in for a built-in Omarchy widget, as `omarchy plugin clone` makes it, and only while it is enabled. It never takes over the tile of another plugin, or the settings that come with it.
- A failed helper edit leaves `shell.json` unchanged by that edit. The bar itself removes a folder separately, before the helper puts the widgets back. The helper reports failures by notification and in the user journal (`journalctl --user -t bar-folder`) without listing the folder contents. A saved setting that no longer applies is left out without a notification, and the journal says so. The log can name individual widget ids, not their settings.

## Trust

Widgets inside the folder run with the same rights as on the bar, in the same process as the shell, and Omarchy plugins are not sandboxed. Only put plugins into the folder that you would also trust on your bar.
