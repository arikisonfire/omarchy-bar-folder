#!/bin/bash
# Moves widgets between the bar layout and Bar Folder, atomically.
#
#   layout.sh setup   <id>...                                  first run: move these widgets into the folder
#   layout.sh absorb  <id> [index] [--entry-env]               bar -> folder (index -1 = end)
#   layout.sh release <id> [anchor-id] [before|after] [nth] [--from <i>] [--entry-env]
#                                                              folder -> bar, next to anchor
#                                                              (default: just before the folder icon)
#   layout.sh reorder <id> <index> [--from <i>] [--entry-env]  move a tile inside the folder
#   layout.sh settings <id> --from <i>                         save a tile's inline settings (JSON on stdin, see below)
#   layout.sh release-all                                      put every widget back on the bar (before uninstalling)
#   layout.sh reserve                                         prepare a private, empty recovery file
#   layout.sh discard <name>                                  remove an unused (empty) file
#   layout.sh put-back <section> <index> <count> [name]        restore widgets after the folder leaves the bar
#
# The folder entry lists its tiles in `widgets`. A plain id is a widget whose
# inline bar settings live in widgetSettings[id], as in earlier versions. A
# widget that is already in the folder can come in again (one tray widget per
# tray app, say); every further instance is an object like a bar entry,
# {"id": ..., <its settings>}. So there is at most one plain id per widget and
# widgetSettings stays unambiguous.
#
#   - `absorb --entry-env` moves the dragged bar entry, read from
#     $BAR_FOLDER_ENTRY. It is never taken from the command line, which other
#     local accounts can read in /proc. Without the flag the first entry with
#     the id moves.
#   - One variable takes 128 KiB at most, so a longer $BAR_FOLDER_ENTRY goes on
#     in $BAR_FOLDER_ENTRY_2, up to $BAR_FOLDER_ENTRY_9.
#   - `--from <i>` names the tile by its position in `widgets`, so the right
#     one of several instances moves; without it the first tile with the id.
#     With `--entry-env` (release, reorder) $BAR_FOLDER_ENTRY holds the tile
#     as the folder showed it, and the command only runs while position <i>
#     still holds exactly that entry: a list that changed in the meantime
#     moves nothing rather than another instance with other settings.
#   - `release ... <nth>` lands next to the nth bar entry (from 0, in bar order)
#     with the anchor id. The folder sends that id in $BAR_FOLDER_ANCHOR, with
#     an empty argument in its place: a custom module may have any text for one.
#   - With $BAR_FOLDER_HIDING, `release` shows a notification that the widget is
#     on the bar but hides itself there at the moment. The variable holds the
#     name of its plugin.
#   - `put-back` gets the complete folder entry from the private file named by
#     `reserve` (older versions sent a subset via $BAR_FOLDER_ENTRY). It waits
#     for the bar to drop the entry, then puts the widgets inside where
#     the folder was. <count> is how many folders the bar held before: while it
#     still holds that many, nothing is changed.
#   - A custom module of the bar (an entry with `type`, `exec` or `source`) is
#     no widget of a plugin and cannot go into the folder. Neither can a widget
#     that works only on the bar, as resolve-widgets.sh tells: that one exits
#     with 66, and the notification says why.
#   - `settings` saves the inline settings a widget inside the folder saved,
#     as a change of that one tile in the current shell.json, under the same
#     lock as every layout change. Standard input holds one JSON object,
#       {"tile": <the tile as stored in `widgets`>,
#        "expected": <the settings the widget started from>,
#        "values": <its new settings>},
#     at most 1 MiB and never on a command line. The tile is the one at
#     position <i> while that still holds it, else the only tile equal to it.
#     The settings land only while the tile still has the expected ones.
#     Otherwise nothing is written and the command exits with 75 (EX_TEMPFAIL),
#     without a notification: the tile has left the folder, or its settings
#     changed meanwhile, and the folder then shows the widget what shell.json
#     holds.
#
# Inline bar settings travel along both ways. Built-in tiles (builtin.*) have
# no bar widget, so releasing one just removes it. Entries of the bar that were
# not dragged stay as they are, also when they equal the one that moves. No
# layout edit runs unless the user drags something or confirms setup, or a
# widget inside the folder saves its settings. A failed command leaves
# shell.json as it was, logs why to the user journal (journalctl --user -t
# bar-folder) and shows a notification. Only the first folder entry of the bar
# layout is ever read or changed.

set -euo pipefail

FOLDER_ID="io.github.arikisonfire.bar-folder"

here=${BASH_SOURCE[0]%/*}
[[ $here != "${BASH_SOURCE[0]}" ]] || here=.

# Omarchy's session sets it; a terminal outside of it (SSH, say) may not.
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"

# The entry in $BAR_FOLDER_ENTRY and the variables that go on with it. It stays
# in this shell and reaches jq through a pipe (printf is a builtin): no command
# starts with a variable of that length.
sent=${BAR_FOLDER_ENTRY:-}
for piece in BAR_FOLDER_ENTRY_{2..9}; do sent+=${!piece:-}; done
unset BAR_FOLDER_ENTRY BAR_FOLDER_ENTRY_{2..9}

# Set by the folder when what is dragged out shows nothing on the bar for now.
hiding=${BAR_FOLDER_HIDING:-}
# The id of the bar entry next to which a tile lands (release).
beside=${BAR_FOLDER_ANCHOR:-}
unset BAR_FOLDER_HIDING BAR_FOLDER_ANCHOR

# As in omarchy-shell-config, which defines it again: for errors found before
# it is sourced.
fail() {
  echo "${0##*/}: $*" >&2
  exit 1
}

valid_id() {
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $1 != *..* && $1 != "$FOLDER_ID" ]]
}

# Anything on the bar can be the place next to which a tile lands, also a
# custom module, whose id may be any text.
valid_anchor() {
  [[ -n $1 && $1 != *[[:cntrl:]]* ]]
}

# jq repeats values from shell.json in its own error messages, so only errors
# raised here, which start with this mark, reach the journal word for word (see
# log_errors).
HELPERS='
  def stop($why): error("bar-folder: " + $why);
  def entry_id: if type == "object" then (.id // "" | tostring) else tostring end;
  def as_object: if type == "object" then . else {id: tostring} end;
  def object_or($else): if type == "object" then . else $else end;
  # What the bar takes for a custom module (BarModel.customModuleType).
  def is_custom: type == "object"
    and ([.type, .exec, .source] | any(.[]; . != null and . != false and . != "" and . != 0));
  # Every section that holds widgets, in bar order (Omarchy 4.5), then any
  # section this script does not know yet.
  def sections:
    ["left", "centerBegin", "center", "centerEnd", "right", "tray"] as $known
    | ((.bar.layout // {}) | to_entries | map(select(.value | type == "array") | .key)) as $have
    | ($known | map(. as $s | select($have | index($s) != null))) + ($have - $known);
  def bar_entries:
    sections[] as $s | .bar.layout[$s] | to_entries[] | {section: $s, index: .key, entry: .value};
  def insert_at($item; $index):
    if $index < 0 or $index > length then . + [$item] else .[:$index] + [$item] + .[$index:] end;
  # Only the first folder entry counts, for reading and for writing alike.
  def folder_location: first(bar_entries | select(.entry | entry_id == $folder) | [.section, .index]) // null;
  def folder_count: [bar_entries | select(.entry | entry_id == $folder)] | length;
  def folder_entry: first(bar_entries | select(.entry | entry_id == $folder) | .entry | as_object) // null;
  def folder_update(f):
    folder_location as $f
    | if $f == null then . else .bar.layout[$f[0]][$f[1]] |= (as_object | f) end;
  def require_folder: if folder_location == null then stop("Bar Folder is not on the bar") else . end;
  # The tiles of a folder entry. Anything but a list, which only an edit by
  # hand can leave there, counts as none, as in the folder itself.
  def tile_list: .widgets | if type == "array" then . else [] end;
  def folder_widgets: (folder_entry // {}) | tile_list;
  def has_plain($id): folder_widgets | any(.[]; type == "string" and . == $id);
  def first_location($id): first(bar_entries | select(.entry | entry_id == $id) | [.section, .index]) // null;
  # The same without custom modules, which may have the id of a widget.
  def widget_location($id):
    first(bar_entries | select(.entry | entry_id == $id and (is_custom | not)) | [.section, .index]) // null;
  # The dragged entry. The bar has just put it next to the folder icon, so of
  # several equal ones (two spacers, say) it is the one nearest to that.
  def entry_location($id; $entry):
    folder_location as $f
    | [bar_entries | select((.entry | entry_id == $id) and ((.entry | as_object) == $entry)) | [.section, .index]] as $all
    | ($all | map(select(.[0] == $f[0])) | min_by((.[1] - $f[1]) | fabs)) // $all[0];
  def settings_at($p): .bar.layout[$p[0]][$p[1]] | if type == "object" then del(.id) else {} end;
  def drop_at($p): .bar.layout[$p[0]] |= del(.[$p[1]]);
  # widgetSettings[$id] belongs to the plain id; nothing stale may outlive it.
  def set_settings($id; $inline):
    (.widgetSettings | object_or({})) as $all
    | if ($inline | length) > 0 then .widgetSettings = ($all + {($id): $inline})
      elif .widgetSettings != null then .widgetSettings = ($all | del(.[$id]))
      else . end;
  # The tile to move: position $from when it holds $id (and is $tile, when
  # the folder sent it), else the first $id.
  def tile_index($id; $from; $tile):
    folder_widgets as $w
    | if $from == null then (first($w | to_entries[] | select(.value | entry_id == $id) | .key) // null)
      elif $from < ($w | length) and ($w[$from] | entry_id) == $id
           and ($tile == null or $w[$from] == $tile) then $from
      else null end;
  # The bar entry a tile stands for, with its settings.
  def tile_entry($host; $tile):
    if ($tile | type) == "object" then {id: ($tile | entry_id)} + ($tile | del(.id))
    else
      ($host.widgetSettings | object_or({}) | .[$tile | entry_id] | object_or({}) | del(.id)) as $saved
      | {id: ($tile | entry_id)} + $saved
    end;
  # The bar entries of every tile of a folder entry, in order. Tiles the folder
  # draws itself (builtin.*) have none, and neither has anything that is no
  # widget.
  def bar_entries_of($host):
    [($host | tile_list)[]
     | select(type == "string" or (type == "object" and (.id | type) == "string"))
     | select(entry_id | . != "" and (startswith("builtin.") | not))
     | tile_entry($host; .)];
  # `settings`: the tile at position $from while it still holds $tile, else
  # the only tile equal to it; null when there is none, or more than one.
  def tile_at($tile; $from):
    folder_widgets as $w
    | if $from < ($w | length) and $w[$from] == $tile then $from
      else [$w | to_entries[] | select(.value == $tile) | .key] | if length == 1 then .[0] else null end
      end;
  # The inline settings the tile at $i keeps: its own, or widgetSettings[id].
  def tile_settings($i):
    folder_widgets[$i] as $t
    | if ($t | type) == "object" then $t | del(.id)
      else folder_entry.widgetSettings | object_or({}) | .[$t | entry_id] | object_or({})
      end;
  # What saving the settings $p.values of the tile $p.tile, which had
  # $p.expected, comes to: "write <i>" for the tile at <i>, "same" when it
  # has them already, "gone" when the folder no longer holds the tile there,
  # "changed" when its settings changed meanwhile.
  def settings_verdict($p):
    ($p.values | del(.id)) as $values
    | if folder_location == null then "gone"
      else tile_at($p.tile; $from) as $i
        | if $i == null then
            (if ($p.tile | type) == "object" and tile_at({id: $id} + $values; $from) != null
             then "same" else "gone" end)
          else tile_settings($i) as $s
            | if $s == $values then "same"
              elif $s == ($p.expected | del(.id)) then "write \($i)"
              else "changed" end
          end
      end;
'

# The largest settings payload `settings` takes, in bytes.
SETTINGS_MAX=1048576
# The exit status of a change that no longer applies and was left out.
LEFT_OUT=75
# The exit status when a widget stays on the bar because it works only there.
BAR_ONLY=66

# `settings` reads its payload from stdin before it takes the lock, so a slow
# writer never holds up other changes. The payload stays in this shell; jq
# gets it through a pipe (printf is a builtin), never as an argument.
read_settings() {
  payload=$(head -c $((SETTINGS_MAX + 1)))
  local bytes
  bytes=$(LC_ALL=C; printf '%s' "${#payload}")
  ((bytes <= SETTINGS_MAX)) || fail "the settings of $id are larger than $SETTINGS_MAX bytes"
  printf '%s' "$payload" | jq -n -e --arg id "$id" '
    [inputs] | length == 1 and (.[0] | type == "object"
      and (.values | type == "object") and (.expected | type == "object")
      and ((.tile | type) == "string" and .tile == $id
        or (.tile | type) == "object" and (.tile.id | type) == "string" and .tile.id == $id
          and (.tile | del(.id)) == (.expected | del(.id))))
  ' >/dev/null 2>&1 || fail "the saved settings of $id are not valid"
}

# Reserve an empty file before a drag. FileView keeps an existing file's
# mode, but would create a new file with the shell's (often public) umask.
state=${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/bar-folder
private_dir() {
  # A setgid or sticky bit, often inherited, gives nobody else access.
  [[ $state == /* && -d $state && ! -L $state && -O $state && $(stat -c %a -- "$state") =~ ^[0-7]?700$ ]]
}
private_file() {
  [[ $1 =~ ^entry-[a-zA-Z0-9]{12}\.json$ ]] && private_dir || return 1
  local file=$state/$1
  [[ -f $file && ! -L $file && -O $file && $(stat -c %a:%h -- "$file") == 600:1 ]]
}
reserve() {
  local file
  umask 077
  [[ $state == /* ]] || exit 1
  # Below a folder with a default ACL the umask does not count, -m does.
  mkdir -p -m 700 -- "$state"
  private_dir || exit 1
  cd -- "$state"
  file=$(mktemp -- entry-XXXXXXXXXXXX.json)
  printf '%s\n' "$file"
}

# Read a private copy directly. The environment is only for older callers.
folder_data() {
  if [[ -n $ticket ]]; then cat <"$state/$ticket"; else printf '%s' "$sent"; fi
}
check_sent_folder() {
  folder_data | jq -n -e --arg folder "$FOLDER_ID" '
    [inputs] | length == 1 and (.[0] | type == "object" and .id == $folder)
  ' >/dev/null 2>&1 || fail "the sent entry is not the folder's"
}

# Waits until the bar holds fewer than $count folders: it plays an animation
# before it drops the entry of an icon pulled off it. A folder that stays keeps
# its icons, so there is nothing to do.
wait_until_gone() {
  local tries gone=""
  for ((tries = 0; tries < 25; tries++)); do
    gone=$(jq --arg folder "$FOLDER_ID" --argjson count "$count" \
      "$NORMALIZE | $HELPERS folder_count < \$count" "$(source_file)" 2>/dev/null) || gone=""
    if [[ $gone == true ]]; then return 0; fi
    sleep 0.2
  done
  [[ $gone == false ]] || fail "could not read shell.json"
  echo "${0##*/}: the folder is still on the bar and keeps its icons" >&2
  exit "$LEFT_OUT"
}

# Ends here for a widget that works only on the bar, or when nobody can tell.
check_works_inside() {
  local answer bar_only
  valid_id "$1" || fail "invalid id: $1"
  answer=$(BAR_FOLDER_WIDGETS="[\"$1\"]" BAR_FOLDER_LEAVING=$1 "$here/resolve-widgets.sh") || fail "could not look up $1"
  bar_only=$(jq 'if type == "array" and length == 1 then .[0].barOnly == true else error("no answer") end' \
    <<<"$answer") || fail "could not look up $1"
  if [[ $bar_only == true ]]; then
    echo "${0##*/}: $1 works only on the bar and stays there" >&2
    exit "$BAR_ONLY"
  fi
}

# With --entry-env, release and reorder get the dragged tile in
# $BAR_FOLDER_ENTRY: as stored in `widgets`, so a plain id or an object with
# that id. It only ever narrows down which tile may move (see tile_index).
check_sent_tile() {
  [[ -n $sent ]] || fail "no dragged tile in BAR_FOLDER_ENTRY"
  [[ $from != null ]] || fail "--entry-env needs --from"
  printf '%s' "$sent" | jq -n -e --arg id "$id" '
    [inputs] | length == 1 and (.[0] | (if type == "object" then (.id // "" | tostring) else tostring end) == $id)
  ' >/dev/null 2>&1 || fail "the dragged tile is not a $id tile"
}

# Runs in a subshell, so the helper's own EXIT trap (it removes its temp file)
# fires there and a failure here can still be reported below. Any command that
# fails unexpectedly ends it.
main() {
  local positional=() from=null from_env=false
  while (($#)); do
    case $1 in
      --entry-env) from_env=true ;;
      --from)
        shift
        [[ ${1:-} =~ ^[0-9]+$ ]] || fail "invalid tile position: ${1:-}"
        from=$1
        ;;
      --*) fail "unknown option: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  set -- ${positional[@]+"${positional[@]}"}
  if [[ $from_env == false && $command != put-back ]]; then sent=""; fi

  source omarchy-shell-config

  # The helper writes a temp file and moves it over shell.json. From /tmp that
  # move is a copy to another file system; next to shell.json it is a rename.
  config_dir=$(dirname -- "$CONFIG_FILE")
  mkdir -p -- "$config_dir"
  export TMPDIR=$config_dir

  if [[ $command == settings ]]; then
    (($# == 1)) || fail "usage: settings <id> --from <i> (the settings on stdin)"
    id=$1
    valid_id "$id" || fail "invalid id: $id"
    [[ $from != null ]] || fail "settings needs --from"
    [[ $from_env == false ]] || fail "settings takes its tile on stdin"
    read_settings
  fi

  if [[ $command == put-back ]]; then
    (($# == 3 || $# == 4)) || fail "usage: put-back <section> <index> <count> [name]"
    local ticket=${4:-}
    if (($# == 4)); then
      private_file "$ticket" 2>/dev/null || fail "invalid recovery file"
    fi
    section=$1
    index=$2
    count=$3
    [[ $section =~ ^(left|centerBegin|center|centerEnd|right|tray)$ ]] || fail "invalid section: $section"
    [[ $index =~ ^[0-9]{1,6}$ ]] || fail "invalid index: $index"
    [[ $count =~ ^[1-9][0-9]{0,5}$ ]] || fail "invalid count: $count"
    check_sent_folder
    # Before the lock, which would hold up other changes meanwhile.
    wait_until_gone
  fi

  if [[ $command == absorb ]]; then check_works_inside "${1:-}"; fi

  # Serialize edits: every command reads shell.json, changes it and writes it
  # back, and two quick drags would otherwise overwrite each other. The lock is
  # taken on the config directory itself, so no lock file is created.
  exec {lock_fd}<"$config_dir"
  flock -w 10 "$lock_fd" || fail "timed out waiting for another layout change"

  case $command in
    setup)
      for id in "$@"; do valid_id "$id" || fail "invalid id: $id"; done
      ids=$(if (($#)); then printf '%s\n' "$@"; fi | jq -R . | jq -s -c 'map(select(. != ""))')
      commit "$NORMALIZE | $HELPERS
        require_folder
        | folder_update(.widgets = tile_list)
        | reduce \$ids[] as \$id (.;
            if (folder_widgets | any(.[]; entry_id == \$id)) then . else
              widget_location(\$id) as \$p
              | (if \$p == null then {} else settings_at(\$p) end) as \$inline
              | (if \$p == null then . else drop_at(\$p) end)
              | folder_update(.widgets = (tile_list + [\$id]) | set_settings(\$id; \$inline))
            end)
      " --arg folder "$FOLDER_ID" --argjson ids "$ids"
      ;;

    absorb)
      (($# >= 1 && $# <= 2)) || fail "usage: absorb <id> [index] [--entry-env]"
      id=$1
      index=${2:--1}
      valid_id "$id" || fail "invalid id: $id"
      [[ $index =~ ^-?[0-9]+$ ]] || fail "invalid index: $index"
      if [[ $from_env == true ]]; then
        [[ -n $sent ]] || fail "no dragged entry in BAR_FOLDER_ENTRY"
        printf '%s' "$sent" | jq -n -e --arg id "$id" '
          [inputs] | length == 1 and (.[0] | type == "object" and (.id | type) == "string" and .id == $id)
        ' >/dev/null 2>&1 || fail "the dragged entry is not a $id entry"
      fi
      commit "$NORMALIZE | $HELPERS
        require_folder
        | \$sent[0] as \$entry
        | (if \$entry == null then first_location(\$id) else entry_location(\$id; \$entry) end) as \$p
        | if \$p == null then stop(\"\(\$id) is no longer on the bar\") else . end
        | if .bar.layout[\$p[0]][\$p[1]] | is_custom then stop(\"\(\$id) is a custom module of the bar\") else . end
        | settings_at(\$p) as \$inline
        | has_plain(\$id) as \$again
        | drop_at(\$p)
        | folder_update(
            if \$again then .widgets = (tile_list | insert_at({id: \$id} + \$inline; \$index))
            else .widgets = (tile_list | insert_at(\$id; \$index)) | set_settings(\$id; \$inline) end)
      " --arg folder "$FOLDER_ID" --arg id "$id" --argjson index "$index" --slurpfile sent <(printf '%s' "$sent")
      ;;

    release)
      (($# >= 1 && $# <= 4)) || fail "usage: release <id> [anchor] [before|after] [nth] [--from <i>]"
      id=$1
      anchor=${2:-${beside:-$FOLDER_ID}}
      side=${3:-before}
      nth=${4:-0}
      valid_id "$id" || fail "invalid id: $id"
      valid_anchor "$anchor" || fail "invalid anchor"
      [[ $side == before || $side == after ]] || fail "invalid side: $side"
      [[ $nth =~ ^[0-9]+$ ]] || fail "invalid anchor position: $nth"
      if [[ $from_env == true ]]; then check_sent_tile; fi
      commit "$NORMALIZE | $HELPERS
        (folder_entry // {}) as \$host
        | tile_index(\$id; \$from; \$sent[0]) as \$i
        | if \$i == null then stop(\"\(\$id) is not in the folder there\") else . end
        | (folder_widgets[\$i]) as \$tile
        | tile_entry(\$host; \$tile) as \$entry
        | folder_update(
            .widgets = (tile_list | del(.[\$i]))
            | if (\$tile | type) != \"object\" then set_settings(\$id; {}) else . end)
        | if (\$id | startswith(\"builtin.\")) then . else
            ([bar_entries | select(.entry | entry_id == \$anchor) | [.section, .index]]) as \$anchors
            | (\$anchors[\$nth] // \$anchors[0] // null) as \$a
            | if \$a != null then
                .bar.layout[\$a[0]] |= insert_at(\$entry; (if \$after then \$a[1] + 1 else \$a[1] end))
              else
                folder_location as \$f
                | if \$f == null then .bar.layout.right = ((.bar.layout.right // []) + [\$entry])
                  else .bar.layout[\$f[0]] |= insert_at(\$entry; \$f[1]) end
              end
          end
      " --arg folder "$FOLDER_ID" --arg id "$id" --rawfile anchor <(printf '%s' "$anchor") --argjson nth "$nth" \
        --argjson from "$from" --slurpfile sent <(printf '%s' "$sent") \
        --argjson after "$([[ $side == after ]] && echo true || echo false)"
      ;;

    release-all)
      # Before uninstalling: every widget goes back to the bar, just before the folder.
      commit "$NORMALIZE | $HELPERS
        folder_entry as \$host
        | if \$host == null then . else
            folder_location as \$f
            | folder_update(.widgets = [] | del(.widgetSettings))
            | .bar.layout[\$f[0]] |= .[:\$f[1]] + bar_entries_of(\$host) + .[\$f[1]:]
          end
      " --arg folder "$FOLDER_ID"
      ;;

    put-back)
      commit "$NORMALIZE | $HELPERS
        if (\$sent | length) != 1 or (\$sent[0] | type) != \"object\" or \$sent[0].id != \$folder
          then stop(\"invalid recovery data\") else . end
        | \$sent[0] as \$host
        | if folder_count >= \$count then stop(\"the folder is on the bar again\") else . end
        | .bar.layout[\$section] = (.bar.layout[\$section] // []
            | if type == \"array\" then .[:\$index] + bar_entries_of(\$host) + .[\$index:]
              else stop(\"the bar section \(\$section) is no list\") end)
      " --arg folder "$FOLDER_ID" --arg section "$section" --argjson index "$index" --argjson count "$count" \
        --slurpfile sent <(folder_data)
      ;;

    reorder)
      (($# == 2)) || fail "usage: reorder <id> <index> [--from <i>]"
      id=$1
      index=$2
      valid_id "$id" || fail "invalid id: $id"
      [[ $index =~ ^[0-9]+$ ]] || fail "invalid index: $index"
      if [[ $from_env == true ]]; then check_sent_tile; fi
      commit "$NORMALIZE | $HELPERS
        tile_index(\$id; \$from; \$sent[0]) as \$i
        | if \$i == null then stop(\"\(\$id) is not in the folder there\") else . end
        | folder_update(
            tile_list as \$w
            | .widgets = ((\$w | del(.[\$i])) | insert_at(\$w[\$i]; \$index)))
      " --arg folder "$FOLDER_ID" --arg id "$id" --argjson index "$index" --argjson from "$from" \
        --slurpfile sent <(printf '%s' "$sent")
      ;;

    settings)
      # Under the lock: where the tile is now, and whether it still has the
      # settings the widget started from. Then the commit checks it again,
      # on the file it rewrites.
      verdict=$(jq -r --slurpfile p <(printf '%s' "$payload") --arg folder "$FOLDER_ID" --arg id "$id" \
        --argjson from "$from" "$NORMALIZE | $HELPERS settings_verdict(\$p[0])" "$(source_file)") \
        || fail "could not read shell.json"
      case $verdict in
        same) exit 0 ;;
        gone)
          echo "${0##*/}: the settings of $id were not saved: its tile is no longer in the folder there" >&2
          exit "$LEFT_OUT"
          ;;
        changed)
          echo "${0##*/}: the settings of $id were not saved: they changed in shell.json meanwhile" >&2
          exit "$LEFT_OUT"
          ;;
        "write "*) at=${verdict#write } ;;
        *) fail "could not read shell.json" ;;
      esac
      [[ $at =~ ^[0-9]+$ ]] || fail "could not read shell.json"
      commit "$NORMALIZE | $HELPERS
        \$p[0] as \$p
        | if settings_verdict(\$p) != \"write \(\$at)\" then stop(\"shell.json changed while saving\") else . end
        | (\$p.values | del(.id)) as \$values
        | folder_update(
            if (.widgets[\$at] | type) == \"object\" then .widgets[\$at] = ({id: \$id} + \$values)
            else set_settings(\$id; \$values) end)
      " --slurpfile p <(printf '%s' "$payload") --arg folder "$FOLDER_ID" --arg id "$id" \
        --argjson from "$from" --argjson at "$at"
      ;;

    *)
      fail "unknown command: $command"
      ;;
  esac
}

# What the notification says about a command that ended with $status.
notice() {
  local id=${1:-} what
  valid_id "$id" || id="a widget"
  if ((status == BAR_ONLY)); then
    echo "$id works only on the bar, so it stays there."
    return
  fi
  if [[ $command == put-back ]]; then
    echo "The folder left the bar, but its icons could not be put back. See Recovery in the Bar Folder README."
    return
  fi
  case $command in
    setup) what="move the default icons into the folder" ;;
    absorb) what="move $id into the folder" ;;
    release) what="put $id back on the bar" ;;
    release-all) what="put the icons back on the bar" ;;
    reorder) what="move $id inside the folder" ;;
    settings) what="save the settings of $id" ;;
    *) what="change the bar layout" ;;
  esac
  echo "Could not $what. Nothing was changed. Details: journalctl --user -t bar-folder"
}

# The journal may be read by other accounts (the groups adm, wheel and
# systemd-journal), and jq names the values it stumbled over. Its messages are
# kept back, apart from the ones above and two that hold no value: broken JSON,
# which gives a line and a column, and a full disk.
journal_lines() {
  local line
  while IFS= read -r line; do
    case $line in
      "jq: error"*": bar-folder: "*) printf '%s\n' "${0##*/}: ${line#*: bar-folder: }" ;;
      "jq: parse error: "* | "jq: error: writing output failed: "*) printf '%s\n' "$line" ;;
      jq:* | *"$FOLDER_ID"*) printf '%s\n' "${0##*/}: jq could not apply the change (its message is left out, it may hold settings)" ;;
      *) printf '%s\n' "$line" ;;
    esac
  done
}

log_errors() {
  if command -v logger >/dev/null 2>&1; then journal_lines | logger -t bar-folder; else cat >/dev/null; fi
}

# notify <title> <text>. After `--` no name passes for an option.
notify() {
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -a "Bar Folder" -- "$1" "$2" >/dev/null 2>&1 || true
  fi
}

command=${1:-}
shift || true

# No shell.json access or diagnostics containing state paths. The widget
# handles a missing reservation before the bar can remove the folder.
case $command in
  reserve) (($# == 0)) || exit 1; reserve 2>/dev/null; exit 0 ;;
  discard)
    (($# == 1)) && private_file "$1" && [[ ! -s $state/$1 ]] || exit 1
    rm -- "$state/$1" 2>/dev/null
    exit 0
    ;;
esac

# Not as part of an `||` list or a condition: bash ignores `set -e` in all of
# main there, and a change that could not be written would pass for done.
set +e
(
  set -e
  main "$@"
) 2> >(log_errors)
status=$?
set -e

# A change that no longer applies was left out on purpose.
if ((status != 0 && status != LEFT_OUT)); then
  notify "Bar Folder" "$(notice "${1:-}")"
# The folder had a tile for it, and the bar shows nothing for now.
elif [[ $status == 0 && $command == release && -n $hiding ]]; then
  notify "$hiding is on the bar" "It hides itself at the moment and appears once it has something to show."
fi
exit "$status"
