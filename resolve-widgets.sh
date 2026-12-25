#!/bin/bash
# Resolves the widgets in the folder to their QML entry points.
#
#   BAR_FOLDER_WIDGETS='["omarchy.audio", ...]' resolve-widgets.sh
#   ->  JSON array of {id, pluginId, url, name, builtin, firstParty, clonedFrom,
#                      loader, serviceUrl, panelUrl, keepLoaded, manifest, barOnly}
#
# Ids starting with `builtin.` are tiles Bar Folder draws itself.
#
# It fails, printing nothing, when it cannot tell what the shell would do:
#   - shell.json holds anything but one JSON object, so nobody knows which
#     plugins are disabled (a missing or empty one is empty, as for the shell);
#   - the plugins that come with Omarchy cannot be read, so nobody knows which
#     ids are theirs and whether a clone stands in for the lock screen.
# Bar Folder then keeps what it knew and asks again.
#
# Nothing from shell.json and nothing about the installed plugins goes on a
# command line, which other local accounts can read in /proc: the folder's ids
# arrive in the environment, and shell.json and every manifest with its path
# reach jq on stdin. Every jq command line holds a fixed program only.
#
# Resolution follows the shell's plugin registry, so hosting a widget in the
# folder never loads code the shell itself would refuse to load:
#   - manifests are validated the same way (exactly one JSON object, which
#     JSON.parse would accept; schemaVersion 1; id, name, version, kinds and
#     entryPoints; an id without `/`, `..` or control characters that is no
#     reserved word; entry points relative, without `..`, backslashes or
#     control characters; a valid `barWidget.defaultSection`), and the last
#     valid manifest under an id wins, as in the registry;
#   - a plugin folder whose name holds a line break is skipped;
#   - a plugin that is a whole bar counts only while it is the bar in use;
#   - plugins listed in `disabledPlugins` are not loaded;
#   - first-party plugins win; third-party plugins cannot claim an
#     `omarchy.*` id or the id of a first-party plugin;
#   - a clone (omarchy.clonedFrom, as `omarchy plugin clone` makes it) stands
#     in only for a built-in, and only while that clone is enabled in
#     shell.json or sits in the folder itself. A plugin that names any other
#     plugin as its source never takes over that plugin's tile or settings.
#
# A plugin may have more than its widget, and the shell runs the rest only for
# plugins in the bar layout or in `plugins`. For a third-party plugin that is
# in neither, Bar Folder runs it instead, so there is always exactly one:
#   - `serviceUrl` is its service;
#   - `panelUrl` is its panel or overlay, the one the shell would pick, and
#     `keepLoaded` says that it stays loaded while it is closed.
# `manifest` comes with them, as the shell hands it to the plugin. Clones of
# first-party plugins with the `authentication` capability (lock, polkit) are
# never run here: the shell keeps those isolated from every plugin.
#
# `loader` says that the plugin has a panel, overlay or menu at all, whoever
# runs it. `barOnly` marks a widget that does not work inside the folder, as it
# needs what the shell gives nobody but its own bar or an enabled plugin:
#   - a built-in with a service of its own (media, system updates);
#   - a third-party menu, which reads the list of apps from the shell;
#   - a clone of the lock screen or of polkit.
#
# BAR_FOLDER_LEAVING names a widget that is about to leave the bar (layout.sh
# `absorb`): the answer is the one for the bar without its first entry.

set -euo pipefail

user_dir="$HOME/.config/omarchy/plugins"
system_dir="${OMARCHY_PATH:-/usr/share/omarchy}/shell/plugins"
config_file="$HOME/.config/omarchy/shell.json"
folder_id="io.github.arikisonfire.bar-folder"

# The manifests as scan_manifests prints them -> one list of records, without
# those that are not exactly one JSON object with a string id.
MANIFESTS='
  def no_control: explode | all(.[]; . >= 32);
  def safe_entry: type == "string" and length > 0
    and (startswith("/") | not) and (contains("..") | not) and (contains("\\") | not) and no_control;
  def safe_id: length > 0 and (IN(".", "__proto__", "constructor", "prototype") | not)
    and (contains("/") | not) and (contains("..") | not) and no_control;
  # Omarchy 4.5 rejects the whole manifest when barWidget.defaultSection is
  # set to anything but a bar section.
  def valid_default_section:
    (.barWidget | if type == "object" and has("defaultSection")
      then (.defaultSection | tostring | IN("left", "centerBegin", "center", "centerEnd", "right", "tray"))
      else true end);
  # The registry trims the text and parses it with JSON.parse. Outside
  # strings jq also reads what JSON.parse refuses: NaN, Infinity and numbers
  # such as 01, 1., .5 or +1. So outside strings only punctuation, JSON
  # whitespace, true, false, null and JSON numbers may appear.
  def json_parse_accepts:
    gsub("\"([^\"\\\\]|\\\\.)*\""; " ") | gsub("true|false|null"; " ")
    | test("^[ \\t\\n\\r{}\\[\\],:]*(-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][-+]?[0-9]+)?(?=[ \\t\\n\\r{}\\[\\],:]|$)[ \\t\\n\\r{}\\[\\],:]*)*$");
  def record($kind; $dir):
    ltrimstr("﻿")
    | select(json_parse_accepts)
    | fromjson
    | select(type == "object" and (.id | type == "string"))
    | (.schemaVersion == 1
        and has("name") and has("version") and has("kinds") and has("entryPoints")
        and (.id | safe_id)
        and (.kinds | type == "array" and length > 0)
        and (.entryPoints | type == "object" and ([.[] | safe_entry] | all))
        and valid_default_section) as $valid
    | {
        id,
        firstParty: ($kind == "firstparty"),
        valid: $valid,
        bar: ($valid and (.kinds | index("bar") != null)),
        loader: ($valid and (.kinds | any(.[]; IN("panel", "overlay", "menu")))),
        menu: ($valid and (.kinds | index("menu") != null)),
        service: ($valid and (.kinds | index("service") != null)),
        authentication: ((.omarchy | objects | .capabilities | arrays) // [] | index("authentication") != null),
        clonedFrom: ((.omarchy | objects | .clonedFrom | strings) // ""),
        keepLoaded: (.keepLoaded == true),
        widget: (if $valid and (.kinds | index("bar-widget") != null) and (.entryPoints.barWidget | type == "string")
          then {
            name: ((.barWidget | objects | .displayName | strings) // (.name | tostring)),
            path: ($dir + "/" + .entryPoints.barWidget),
            servicePath: (if (.kinds | index("service") != null) and (.entryPoints.service | type == "string")
              then $dir + "/" + .entryPoints.service else "" end),
            # The shell loads one of them: the panel, else the overlay.
            panelPath: (first(("panel", "overlay") as $k | select(.kinds | index($k) != null) | $k) as $k
              | if .entryPoints[$k] | type == "string" then $dir + "/" + .entryPoints[$k] else "" end) // "",
            # As publicPluginManifest in the shell: plugins find their bundled
            # scripts through __sourceDir.
            manifest: (. + {__sourceDir: $dir} | del(.__isFirstParty, .__hostCapabilities))
          }
          else null end)
      };
  split("\u0000") as $parts
  | [range(0; ($parts | length) - 2; 3) as $i
     | $parts[$i] as $kind | $parts[$i + 1] as $dir
     | $parts[$i + 2] | try record($kind; $dir) catch empty]'

# One manifest as its kind, its directory and its text, each ended by a NUL,
# which no path holds. read and printf are builtins, so neither path nor text
# is ever on a command line.
frame() {
  local text=""
  [[ -r $2 && ${2%/*} != *$'\n'* ]] || return 0
  # read fails at the end of the file. When it does not, it stopped at a NUL,
  # which no JSON text holds.
  if IFS= read -r -d '' text <"$2"; then return 0; fi
  printf '%s\0%s\0%s\0' "$1" "${2%/*}" "$text"
}

# Every manifest the registry scans, in its order: first-party ones (also
# sibling *.manifest.json files one level deeper), then the user's plugins.
scan_manifests() {
  local file builtin=0
  while IFS= read -r -d '' file; do
    frame firstparty "$file"
    builtin=$((builtin + 1))
  done < <(find "$system_dir" -mindepth 2 -maxdepth 3 -type f \( -name manifest.json -o -name '*.manifest.json' \) -print0 2>/dev/null | sort -z)
  if ! wait "$!" || ((builtin == 0)); then
    echo "${0##*/}: could not read the plugins that come with Omarchy" >&2
    return 1
  fi
  for file in "$user_dir"/*/manifest.json; do
    if [[ -f $file ]]; then frame thirdparty "$file"; fi
  done
}

records=$(scan_manifests | jq -c -R -s "$MANIFESTS")

config='{}'
if [[ -e $config_file ]]; then
  config=$(jq -c -s 'if length == 0 then {} elif length == 1 and (.[0] | type) == "object" then .[0]
    else error("not one object") end' 2>/dev/null <"$config_file") || {
    echo "${0##*/}: shell.json does not hold one JSON object" >&2
    exit 1
  }
fi

# printf is a shell builtin: the manifests and shell.json reach jq through the
# pipe without a command line of their own.
printf '%s\n%s\n' "$records" "$config" | jq -n --arg folder "$folder_id" '
  def entry_id: if type == "object" then (.id // "" | tostring) else tostring end;
  def valid_id: test("^[A-Za-z0-9][A-Za-z0-9._-]*$") and (contains("..") | not);
  def file_url: "file://" + (split("/") | map(@uri) | join("/"));
  [inputs] as [$records, $config]
  | (($ENV.BAR_FOLDER_WIDGETS // "[]") | try fromjson catch []
     | if type == "array" then map(select(type == "string" and . != "")) else [] end) as $ids
  | {"builtin.notifications": "Notifications"} as $builtins
  | ($records | map(select(.firstParty and .authentication) | .id) | unique) as $authentication
  | ($records | map(select(.valid))) as $valid
  | ($valid | map(select(.firstParty) | .id) | unique) as $first
  # As in the registry: the last valid manifest under an id wins, first-party
  # plugins first; a third-party plugin never takes a first-party or
  # omarchy.* id.
  | (reduce ($valid[] | select(.firstParty)) as $r ({}; .[$r.id] = $r)) as $firstparty
  | (reduce ($valid[] | select((.firstParty | not) and (.id | startswith("omarchy.") | not)
                               and (.id | IN($first[]) | not))) as $r ({}; .[$r.id] = $r)) as $thirdparty
  | [$config.bar | objects | .layout | objects | .[] | arrays | .[] | entry_id] as $placed
  | ($ENV.BAR_FOLDER_LEAVING // "") as $leaving
  | (([$placed | index($leaving) // empty] | first) as $i
     | if $leaving == "" or $i == null then $placed else $placed | del(.[$i]) end) as $placed
  | ($placed + [($config.plugins | arrays | .[] | entry_id),
      ($config.bar | objects | .id | strings)] | map(select(. != ""))) as $referenced
  | (($config.disabledPlugins | arrays) // []) as $disabled
  | (($config.bar | objects | .id | strings | select(. != "")) // "omarchy.bar") as $bar
  | ($referenced + $ids) as $active
  # Plugins the shell does not load as a widget: disabled ones, and bars other
  # than the one in use.
  | def off: (.id | IN($disabled[])) or (.bar and .id != $bar);
  [$ids[] as $id
     | if $builtins[$id] then {id: $id, pluginId: $id, url: "", name: $builtins[$id], builtin: true, serviceUrl: ""}
       elif ($id | valid_id | not) or $id == $folder
       then {id: $id, pluginId: $id, url: "", name: $id, builtin: false, serviceUrl: ""}
       else
         # A built-in is replaced by its enabled clone, as the registry routes
         # calls to it; anything else is the plugin registered under its id.
         ((if $firstparty[$id] then
             [$thirdparty[] | select(.clonedFrom == $id and .widget != null
                                     and (.id | IN($active[])) and (off | not))][0]
           else null end)
          // (($firstparty[$id] // $thirdparty[$id]) as $r
              | if $r != null and $r.widget != null and ($r | off | not) then $r else null end)) as $hit
         | if $hit
           then (($hit.firstParty or ($hit.id | IN($referenced[]))) as $shell_runs_it
                 | ($hit.clonedFrom | IN($authentication[])) as $guarded
                 | (($shell_runs_it or $guarded) | not) as $hosted
                 | (if $hosted and $hit.widget.servicePath != "" then ($hit.widget.servicePath | file_url) else "" end) as $service
                 | (if $hosted and $hit.widget.panelPath != "" then ($hit.widget.panelPath | file_url) else "" end) as $panel
                 | {id: $id, pluginId: $hit.id, url: ($hit.widget.path | file_url), name: $hit.widget.name, builtin: false,
                    firstParty: $hit.firstParty, loader: $hit.loader,
                    clonedFrom: (if $firstparty[$hit.clonedFrom] then $hit.clonedFrom else "" end),
                    serviceUrl: $service, panelUrl: $panel, keepLoaded: $hit.keepLoaded,
                    manifest: (if $service + $panel != "" then $hit.widget.manifest else null end),
                    barOnly: (if $hit.firstParty then $hit.service
                              else ($shell_runs_it | not) and ($hit.menu or $guarded) end)})
           else {id: $id, pluginId: $id, url: "", name: $id, builtin: false, serviceUrl: ""}
           end
       end]
'
