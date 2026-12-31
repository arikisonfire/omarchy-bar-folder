#!/bin/bash
# Tests for layout.sh against throwaway copies of shell.json, using Omarchy's
# own omarchy-shell-config helper. Nothing outside a temporary directory is
# touched, and the running shell is never asked to reload.
#
# Usage: tests/test-layout.sh [path/to/omarchy-shell-config]
#
# jq, notify-send, logger and omarchy-shell are replaced by shims that record
# their arguments (logger also its input), so a canary in a dragged entry or
# in saved settings can be checked against everything other local accounts
# could read in /proc/<pid>/cmdline.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
LAYOUT="$HERE/../layout.sh"
HELPER=${1:-$(command -v omarchy-shell-config || true)}
REAL_JQ=$(command -v jq || true)
[[ -n $HELPER && -f $HELPER ]] || { echo "omarchy-shell-config not found; pass its path" >&2; exit 2; }
[[ -n $REAL_JQ ]] || { echo "jq not found" >&2; exit 2; }
CANARY="CANARY-7f3a9c"

T=$(mktemp -d "${TMPDIR:-/tmp}/bar-folder-test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cp "$HELPER" "$T/bin/omarchy-shell-config"

cat >"$T/bin/jq" <<EOF
#!/bin/bash
printf '%s\0' jq "\$@" >>"$T/argv.log"
exec "$REAL_JQ" "\$@"
EOF
for tool in notify-send omarchy-shell; do
  cat >"$T/bin/$tool" <<EOF
#!/bin/bash
printf '%s\0' $tool "\$@" >>"$T/argv.log"
printf '%s\0' $tool "\$@" >>"$T/$tool.log"
exit 0
EOF
done
cat >"$T/bin/logger" <<EOF
#!/bin/bash
printf '%s\0' logger "\$@" >>"$T/argv.log"
cat >>"$T/logger.log"
EOF
chmod +x "$T/bin/"*

export PATH="$T/bin:$PATH" HOME="$T/home"
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"
CFG="$HOME/.config/omarchy/shell.json"
FOLDER='io.github.arikisonfire.bar-folder'

pass=0
failn=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; failn=$((failn + 1)); }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1"; echo "       want: $3"; echo "       got:  $2"; fi; }
refused() { if [[ $1 -ne 0 ]]; then echo yes; else echo no; fi; }
q() { "$REAL_JQ" -c "$1" "$CFG"; }
hash_cfg() { sha256sum <"$CFG"; }
# The pipe stays open until the script's log writer has ended too, so the logs
# are complete afterwards.
run() { "$LAYOUT" "$@" 2>&1 | cat >/dev/null; return "${PIPESTATUS[0]}"; }
reset_logs() { rm -f "$T/argv.log" "$T/notify-send.log" "$T/logger.log" "$T/omarchy-shell.log"; }
leaked() { cat "$T/argv.log" "$T/logger.log" 2>/dev/null | tr '\0' '\n' | grep -c -- "$CANARY"; }
notified() { if [[ -s $T/notify-send.log ]]; then echo yes; else echo no; fi; }
said() { tr '\0' '|' 2>/dev/null <"$T/notify-send.log"; }
# Temp files of the helper (Omarchy 4.5: tmp.*, 4.6: shell.json.*) and of bash.
stray_tmp() { find "$HOME/.config/omarchy" -maxdepth 1 \( -name 'tmp.*' -o -name 'shell.json.*' -o -name 'sh-thd*' \) | wc -l; }
in_folder() { echo ".bar.layout.$1[] | select(.id == \"$FOLDER\")"; }
TRAY='[.bar.layout.right[] | select(.id == "example.tray") | (.items // ["*"])[0]]'
DRAGGED='{"id":"example.tray","items":["dictation"],"note":"'"$CANARY"'"}'

write_config() { mkdir -p "$(dirname "$CFG")"; cat >"$CFG"; reset_logs; }

# One tray widget per icon, the folder in the right section.
fixture_a() {
  write_config <<EOF
{
  "bar": {
    "layout": {
      "left": [{"id": "omarchy.menu"}],
      "centerBegin": [{"id": "example.countdown"}],
      "center": [{"id": "example.indicators", "alwaysShow": false}],
      "centerEnd": [],
      "right": [
        {"id": "omarchy.system-update"},
        {"id": "example.tray", "items": ["vpn"]},
        {"id": "example.tray", "items": ["cloud"]},
        {"id": "example.tray", "items": ["vault"]},
        $DRAGGED,
        {"id": "example.tray"},
        {"id": "example.sandbox", "protected": "work"},
        {"id": "$FOLDER", "widgets": ["example.plugins", "example.stopwatch"],
         "widgetSettings": {"example.stopwatch": {"minutes": 1}}},
        {"id": "omarchy.audio"},
        {"id": "omarchy.clock", "format": "HH:mm"}
      ],
      "tray": [{"id": "example.panel"}]
    }
  },
  "plugins": []
}
EOF
}

# The folder in centerEnd, other widgets in centerBegin (Omarchy 4.5 sections).
fixture_b() {
  write_config <<EOF
{
  "bar": {
    "layout": {
      "left": [],
      "centerBegin": [{"id": "example.countdown"}, {"id": "omarchy.weather"}],
      "center": [{"id": "omarchy.clock"}],
      "centerEnd": [{"id": "$FOLDER", "widgets": ["omarchy.network"],
                     "widgetSettings": {"omarchy.network": {"showName": true}}}],
      "right": [{"id": "omarchy.audio", "showPercent": true}, {"id": "omarchy.power", "showPercentage": true}]
    }
  }
}
EOF
}

# Several instances of one widget in the folder, each with its own settings.
CLOUD='{"id":"example.tray","items":["cloud"],"note":"'"$CANARY"'"}'
fixture_d() {
  write_config <<EOF
{
  "bar": {
    "layout": {
      "right": [
        {"id": "omarchy.audio"},
        {"id": "$FOLDER", "widgets": ["example.plugins", $CLOUD, {"id": "example.tray", "items": ["vault"]}, "example.tray"],
         "widgetSettings": {"example.tray": {"items": ["dictation"]}}},
        {"id": "omarchy.clock"}
      ]
    }
  }
}
EOF
}

# First run: a default widget with inline settings sits in centerBegin.
fixture_c() {
  write_config <<EOF
{
  "bar": {
    "layout": {
      "centerBegin": [{"id": "omarchy.audio", "showPercent": true}],
      "right": [{"id": "omarchy.bluetooth"}, {"id": "$FOLDER"}]
    }
  }
}
EOF
}

# put-back while the folder stays on the bar only gives up after a while, so it
# runs beside the other tests, with a HOME and shims of its own.
mkdir -p "$T/bin2" "$T/home2/.config/omarchy"
cp "$HELPER" "$T/bin2/omarchy-shell-config"
for tool in notify-send omarchy-shell; do printf '#!/bin/bash\nexit 0\n' >"$T/bin2/$tool"; done
printf '#!/bin/bash\ncat >/dev/null\n' >"$T/bin2/logger"
chmod +x "$T/bin2/"*
printf '{"bar":{"layout":{"right":[{"id":"%s","widgets":["example.one"]}]}}}\n' "$FOLDER" >"$T/home2/.config/omarchy/shell.json"
stays_before=$(sha256sum <"$T/home2/.config/omarchy/shell.json")
HOME="$T/home2" PATH="$T/bin2:$PATH" BAR_FOLDER_ENTRY='{"id":"'"$FOLDER"'","widgets":["example.one"]}' \
  "$LAYOUT" put-back right 0 1 >/dev/null 2>&1 &
stays_pid=$!

echo "== absorb the dragged instance (entry in the environment)"
fixture_a
BAR_FOLDER_ENTRY=$DRAGGED run absorb example.tray -1 --entry-env
check "exit 0" "$?" 0
check "the other instances stay on the bar" "$(q "$TRAY")" '["vpn","cloud","vault","*"]'
check "the widget is last in the folder" "$(q "$(in_folder right) | .widgets")" '["example.plugins","example.stopwatch","example.tray"]'
check "its settings travel along" "$(q "$(in_folder right) | .widgetSettings[\"example.tray\"].items")" '["dictation"]'
check "other widgetSettings untouched" "$(q "$(in_folder right) | .widgetSettings[\"example.stopwatch\"]")" '{"minutes":1}'
check "canary in no argv and no log" "$(leaked)" 0
check "no failure notice on success" "$(notified)" no
check "no temp files left next to shell.json" "$(stray_tmp)" 0

echo "== a second instance of the same widget comes in as its own entry"
reset_logs
BAR_FOLDER_ENTRY='{"id":"example.tray","items":["cloud"]}' run absorb example.tray -1 --entry-env
check "exit 0" "$?" 0
check "it is a tile of its own" "$(q "$(in_folder right) | .widgets")" '["example.plugins","example.stopwatch","example.tray",{"id":"example.tray","items":["cloud"]}]'
check "the first instance keeps its settings" "$(q "$(in_folder right) | .widgetSettings[\"example.tray\"].items")" '["dictation"]'
check "the rest stay on the bar" "$(q "$TRAY")" '["vpn","vault","*"]'
check "canary in no argv" "$(leaked)" 0

echo "== tiles move by position, so the right instance moves"
reset_logs
run reorder example.tray 0 --from 3
check "exit 0" "$?" 0
check "the second instance is first" "$(q "$(in_folder right) | .widgets")" '[{"id":"example.tray","items":["cloud"]},"example.plugins","example.stopwatch","example.tray"]'
before=$(hash_cfg)
run reorder example.tray 0 --from 1
check "a position that holds another widget is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "failure notice shown" "$(notified)" yes
check "notice without entry content" "$(tr '\0' '\n' <"$T/notify-send.log" | grep -c -- "$CANARY")" 0

echo "== each instance goes back where it is dropped (nth, --from)"
reset_logs
run release example.tray example.tray after 1 --from 0
check "exit 0" "$?" 0
check "after the second tray icon on the bar" "$(q "$TRAY")" '["vpn","vault","cloud","*"]'
check "the first instance stays in the folder" "$(q "$(in_folder right) | .widgets")" '["example.plugins","example.stopwatch","example.tray"]'
check "with its settings" "$(q "$(in_folder right) | .widgetSettings[\"example.tray\"].items")" '["dictation"]'
run release example.tray example.tray after 2 --from 2
check "exit 0" "$?" 0
check "after the third tray icon on the bar" "$(q "$TRAY")" '["vpn","vault","cloud","dictation","*"]'
check "settings come back" "$(q '.bar.layout.right[] | select(.id == "example.tray" and .items == ["dictation"]) | .note')" "\"$CANARY\""
check "the folder no longer holds it" "$(q "$(in_folder right) | (.widgets | index(\"example.tray\")) == null and (.widgetSettings | has(\"example.tray\") | not)")" true
check "canary in no argv" "$(leaked)" 0
before=$(hash_cfg)
run release omarchy.clock
check "a widget that is not in the folder is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"

echo "== a dragged tile only moves while its place still holds it (--entry-env)"
fixture_d
BAR_FOLDER_ENTRY='{"id":"example.tray","items":["vault"]}' run reorder example.tray 0 --from 2 --entry-env
check "exit 0" "$?" 0
check "the vault instance is first" "$(q "$(in_folder right) | [.widgets[] | if type == \"object\" then .items[0] else . end]")" '["vault","example.plugins","cloud","example.tray"]'
before=$(hash_cfg)
BAR_FOLDER_ENTRY='{"id":"example.tray","items":["vault"]}' run reorder example.tray 3 --from 2 --entry-env
check "a place now holding another instance is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "failure notice shown" "$(notified)" yes
reset_logs
BAR_FOLDER_ENTRY='{"note":"'"$CANARY"'","items":["cloud"],"id":"example.tray"}' run release example.tray omarchy.clock before --from 2 --entry-env
check "exit 0 (keys in another order)" "$?" 0
check "the cloud instance is back on the bar with its settings" "$(q '[.bar.layout.right[] | [.id, (.items // [])[0]]]')" "[[\"omarchy.audio\",null],[\"$FOLDER\",null],[\"example.tray\",\"cloud\"],[\"omarchy.clock\",null]]"
check "its note came along" "$(q '.bar.layout.right[] | select(.id == "example.tray") | .note')" "\"$CANARY\""
check "the other instances stay in the folder" "$(q "$(in_folder right) | [.widgets[] | if type == \"object\" then .items[0] else . end]")" '["vault","example.plugins","example.tray"]'
check "canary in no argv and no log" "$(leaked)" 0
BAR_FOLDER_ENTRY='"example.tray"' run release example.tray --from 2 --entry-env
check "a plain id goes back too" "$?" 0
check "with the settings kept for it" "$(q '[.bar.layout.right[] | select(.id == "example.tray") | .items[0]]')" '["dictation","cloud"]'
check "and nothing kept for it in the folder" "$(q "$(in_folder right) | [.widgets, (.widgetSettings // {} | has(\"example.tray\"))]")" '[[{"id":"example.tray","items":["vault"]},"example.plugins"],false]'

echo "== a widget that hides itself: a notification says that it is on the bar"
fixture_d
HIDES="It hides itself at the moment and appears once it has something to show."
BAR_FOLDER_HIDING="Night Light" BAR_FOLDER_ENTRY='"example.plugins"' run release example.plugins omarchy.clock before --from 0 --entry-env
check "exit 0" "$?" 0
check "it is on the bar" "$(q '[.bar.layout.right[] | select(.id == "example.plugins")] | length')" 1
check "one notification, with the name of the plugin" "$(said)" "notify-send|-a|Bar Folder|--|Night Light is on the bar|$HIDES|"
check "the name is on no other command line, and in no log" "$(tr '\0' '\n' <"$T/argv.log" | grep -c "Night Light")/$(grep -c "Night Light" "$T/logger.log" 2>/dev/null || true)" 1/0
fixture_d
BAR_FOLDER_HIDING="--help <b>&amp; \$HOME" run release example.plugins
check "a name is text, whatever it looks like" "$(said)" "notify-send|-a|Bar Folder|--|--help <b>&amp; \$HOME is on the bar|$HIDES|"
fixture_d
run release example.plugins
check "a widget that shows itself needs none" "$(said)" ""
fixture_d
BAR_FOLDER_HIDING="Night Light" run release example.plugins --from 1
check "a release that failed says only that" "$(refused $?) $(said | grep -c "is on the bar") $(said | grep -c "Could not put example.plugins back on the bar")" "yes 0 1"
fixture_d
BAR_FOLDER_HIDING="Night Light" run reorder example.plugins 2
BAR_FOLDER_HIDING="Night Light" run absorb omarchy.clock
check "inside the folder it has its tile" "$(said)" ""

echo "== bad dragged tiles change nothing"
fixture_d
before=$(hash_cfg)
BAR_FOLDER_ENTRY='"example.plugins"' run release example.tray --from 1 --entry-env
check "a tile of another widget is refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY='{"id":"example.tray","items":["vault"]}' run release example.tray --from 1 --entry-env
check "another instance's settings are refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY='not json' run reorder example.tray 0 --from 1 --entry-env
check "invalid JSON is refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY="$CLOUD" run release example.tray --entry-env
check "a tile without its place is refused" "$(refused $?)" yes
env -u BAR_FOLDER_ENTRY "$LAYOUT" reorder example.tray 0 --from 1 --entry-env >/dev/null 2>&1
check "the flag without a tile is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "canary never logged" "$(grep -c -- "$CANARY" "$T/logger.log" 2>/dev/null || true)" 0

echo "== bad dragged entries change nothing"
fixture_a
before=$(hash_cfg)
BAR_FOLDER_ENTRY='not json' run absorb example.tray -1 --entry-env
check "invalid JSON refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY='{"id":"omarchy.clock"}' run absorb example.tray -1 --entry-env
check "entry of another widget refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY='{"id":"example.tray","items":["nope"]}' run absorb example.tray -1 --entry-env
check "entry no longer on the bar refused" "$(refused $?)" yes
env -u BAR_FOLDER_ENTRY "$LAYOUT" absorb example.tray -1 --entry-env >/dev/null 2>&1
check "flag without entry refused, no fallback" "$(refused $?)" yes
run absorb example.tray -1 "$DRAGGED"
check "entry on the command line refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "canary never logged" "$(grep -c -- "$CANARY" "$T/logger.log" 2>/dev/null || true)" 0
check "no temp files left" "$(stray_tmp)" 0

echo "== absorb without an entry moves only the first instance"
fixture_a
BAR_FOLDER_ENTRY='not read without the flag' run absorb example.tray
check "exit 0" "$?" 0
check "the other four stay" "$(q "$TRAY")" '["cloud","vault","dictation","*"]'
check "settings of the first instance kept" "$(q "$(in_folder right) | .widgetSettings[\"example.tray\"].items")" '["vpn"]'

echo "== reorder never adds a widget"
fixture_a
before=$(q "$(in_folder right) | .widgets")
run reorder omarchy.clock 0
check "widgets unchanged" "$(q "$(in_folder right) | .widgets")" "$before"
run reorder example.stopwatch 0
check "a real reorder works" "$(q "$(in_folder right) | .widgets")" '["example.stopwatch","example.plugins"]'

echo "== folder in centerEnd: absorb"
fixture_b
run absorb omarchy.audio
check "exit 0" "$?" 0
check "in the folder" "$(q "$(in_folder centerEnd) | .widgets")" '["omarchy.network","omarchy.audio"]'
check "settings kept" "$(q "$(in_folder centerEnd) | .widgetSettings[\"omarchy.audio\"]")" '{"showPercent":true}'
check "off the bar" "$(q '[.bar.layout.right[] | .id]')" '["omarchy.power"]'

echo "== release next to an anchor in centerBegin"
fixture_b
run release omarchy.network omarchy.weather before
check "exit 0" "$?" 0
check "lands before Weather" "$(q '[.bar.layout.centerBegin[] | .id]')" '["example.countdown","omarchy.network","omarchy.weather"]'
check "settings restored" "$(q '.bar.layout.centerBegin[] | select(.id == "omarchy.network") | .showName')" true

echo "== release-all with the folder in centerEnd"
fixture_b
run release-all
check "exit 0" "$?" 0
check "widget back before the folder" "$(q '[.bar.layout.centerEnd[] | .id]')" "[\"omarchy.network\",\"$FOLDER\"]"
check "folder emptied" "$(q "$(in_folder centerEnd) | .widgets")" '[]'

echo "== release without a usable anchor goes just before the folder"
fixture_b
run release omarchy.network does.not.exist after
check "exit 0" "$?" 0
check "before the folder" "$(q '[.bar.layout.centerEnd[] | .id]')" "[\"omarchy.network\",\"$FOLDER\"]"

echo "== first-run setup keeps settings of a widget in centerBegin"
fixture_c
run setup omarchy.audio omarchy.bluetooth builtin.notifications
check "exit 0" "$?" 0
check "widgets" "$(q "$(in_folder right) | .widgets")" '["omarchy.audio","omarchy.bluetooth","builtin.notifications"]'
check "settings kept" "$(q "$(in_folder right) | .widgetSettings[\"omarchy.audio\"]")" '{"showPercent":true}'
check "bar emptied" "$(q '[.bar.layout.centerBegin[], .bar.layout.right[] | .id]')" "[\"$FOLDER\"]"

echo "== first-run setup leaves a custom module with the id of a widget alone"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "omarchy.audio", "exec": "volume"}, {"id": "omarchy.audio", "showPercent": true}, {"id": "$FOLDER"}]}}}
EOF
run setup omarchy.audio
check "exit 0" "$?" 0
check "the module stays, the widget goes in" "$(q '[.bar.layout.right[0], (.bar.layout.right | length)]')" '[{"exec":"volume","id":"omarchy.audio"},2]'
check "with its settings" "$(q "$(in_folder right) | [.widgets, .widgetSettings]")" '[["omarchy.audio"],{"omarchy.audio":{"showPercent":true}}]'

echo "== release-all brings every instance back with its own settings"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "omarchy.audio"},
  {"id": "$FOLDER", "widgets": ["example.tray", {"id": "example.tray", "items": ["cloud"]}, "builtin.notifications"],
   "widgetSettings": {"example.tray": {"items": ["dictation"]}}}]}}}
EOF
run release-all
check "exit 0" "$?" 0
check "both instances back, in order, before the folder" "$(q '[.bar.layout.right[] | [.id, (.items // [])[0]]]')" "[[\"omarchy.audio\",null],[\"example.tray\",\"dictation\"],[\"example.tray\",\"cloud\"],[\"$FOLDER\",null]]"
check "folder emptied" "$(q "$(in_folder right) | [.widgets, has(\"widgetSettings\")]")" '[[],false]'

echo "== hand-edited oddities do not break release-all"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "omarchy.audio"},
  {"id": "$FOLDER", "widgets": ["omarchy.network", 42, null, "builtin.notifications"],
   "widgetSettings": {"omarchy.network": {"x": 1}}}], "tray": "not a list"}}}
EOF
run release-all
check "exit 0" "$?" 0
check "only the real widget comes back" "$(q '[.bar.layout.right[] | .id]')" "[\"omarchy.audio\",\"omarchy.network\",\"$FOLDER\"]"
check "a broken section stays as it was" "$(q '.bar.layout.tray')" '"not a list"'

echo "== concurrent drags do not overwrite each other"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "example.one"}, {"id": "example.two"}, {"id": "example.three"},
  {"id": "$FOLDER", "widgets": []}]}}}
EOF
("$LAYOUT" absorb example.one >/dev/null 2>&1 &
 "$LAYOUT" absorb example.two >/dev/null 2>&1 &
 "$LAYOUT" absorb example.three >/dev/null 2>&1 &
 wait)
check "all three in the folder" "$(q "$(in_folder right) | .widgets | sort")" '["example.one","example.three","example.two"]'
check "none left on the bar" "$(q '[.bar.layout.right[] | .id]')" "[\"$FOLDER\"]"

# A widget inside the folder saves its settings the way Bar Folder sends them:
# the tile, the settings it started from and the new ones on stdin, the tile's
# place in `widgets` as --from.
payload() { printf '{"tile":%s,"expected":%s,"values":%s}' "$1" "$2" "$3"; }
save() {
  printf '%s' "$3" | "$LAYOUT" settings "$1" --from "$2" 2>&1 | cat >/dev/null
  return "${PIPESTATUS[1]}"
}
# How often a widget id is on the bar and in the folder together.
count_id() {
  q "[(.bar.layout[] | arrays | .[] | if type == \"object\" then .id else . end),
      (.bar.layout[] | arrays | .[] | select(type == \"object\" and .id == \"$FOLDER\") | (.widgets // [])[]
        | if type == \"object\" then .id else . end)] | map(select(. == \"$1\")) | length"
}
journal() { grep -c -- "$1" "$T/logger.log" 2>/dev/null || true; }
reloaded() { if [[ -s $T/omarchy-shell.log ]]; then echo yes; else echo no; fi; }
VAULT='{"id":"example.tray","items":["vault"]}'
SAVED='{"items":["dictation","vpn"],"note":"'"$CANARY"'"}'

echo "== settings: a widget saves into its own tile only (plain id)"
fixture_d
save example.tray 3 "$(payload '"example.tray"' '{"items":["dictation"]}' "$SAVED")"
check "exit 0" "$?" 0
check "its settings are saved" "$(q "$(in_folder right) | .widgetSettings[\"example.tray\"]")" "$SAVED"
check "the tiles stay as they were" "$(q "$(in_folder right) | .widgets")" "[\"example.plugins\",$CLOUD,$VAULT,\"example.tray\"]"
check "the bar stays as it was" "$(q '[.bar.layout.right[] | .id]')" "[\"omarchy.audio\",\"$FOLDER\",\"omarchy.clock\"]"
check "canary in no argv and no log" "$(leaked)" 0
check "no notification" "$(notified)" no
check "the shell is asked to reload" "$(reloaded)" yes
check "no temp files left" "$(stray_tmp)" 0

echo "== settings: a further instance saves into its own object"
reset_logs
save example.tray 1 "$(payload "$CLOUD" '{"items":["cloud"],"note":"'"$CANARY"'"}' '{"items":["cloud","sync"],"note":"'"$CANARY"'"}')"
check "exit 0" "$?" 0
check "its object holds the new settings" "$(q "$(in_folder right) | .widgets[1]")" '{"id":"example.tray","items":["cloud","sync"],"note":"'"$CANARY"'"}'
check "the other instances keep theirs" "$(q "$(in_folder right) | [.widgets[2], .widgetSettings[\"example.tray\"]]")" "[$VAULT,$SAVED]"
check "canary in no argv and no log" "$(leaked)" 0

echo "== settings: a save finds its tile after the tiles moved"
run reorder example.tray 0 --from 2
reset_logs
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["vault","keys"]}')"
check "exit 0" "$?" 0
check "it lands in the moved tile" "$(q "$(in_folder right) | .widgets[0]")" '{"id":"example.tray","items":["vault","keys"]}'
check "the tile now at its old place keeps its settings" "$(q "$(in_folder right) | .widgets[2].items")" '["cloud","sync"]'

echo "== settings: a save after its tile went back to the bar changes nothing"
# A widget's save that overlaps a release must not put the released tile back
# into the folder next to its bar copy.
fixture_b
BAR_FOLDER_ENTRY='"omarchy.network"' run release omarchy.network omarchy.weather before --from 0 --entry-env
check "the release: exit 0" "$?" 0
before=$(hash_cfg)
reset_logs
save omarchy.network 0 "$(payload '"omarchy.network"' '{"showName":true}' '{"showName":false,"note":"'"$CANARY"'"}')"
check "the save is left out (exit 75)" "$?" 75
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "the widget is there once, on the bar" "$(count_id omarchy.network)/$(q '[.bar.layout.centerBegin[] | .id] | index("omarchy.network") != null')" 1/true
check "with the settings it took along" "$(q '.bar.layout.centerBegin[] | select(.id == "omarchy.network") | .showName')" true
check "no notification for it" "$(notified)" no
check "the journal says why, without the settings" "$(journal 'no longer in the folder')/$(leaked)" 1/0
fixture_d
BAR_FOLDER_ENTRY="$CLOUD" run release example.tray --from 1 --entry-env
before=$(hash_cfg)
save example.tray 1 "$(payload "$CLOUD" '{"items":["cloud"],"note":"'"$CANARY"'"}' '{"items":["cloud","late"]}')"
check "a further instance: left out too (exit 75)" "$?" 75
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "the instance is on the bar once and out of the folder" "$(q '[.bar.layout.right[] | select(.id == "example.tray") | .items[0]]')/$(q "$(in_folder right) | [.widgets[] | objects | .items[0]]")" '["cloud"]/["vault"]'

echo "== settings: a save before the release travels along with the tile"
fixture_b
save omarchy.network 0 "$(payload '"omarchy.network"' '{"showName":true}' '{"showName":false}')"
check "the save: exit 0" "$?" 0
BAR_FOLDER_ENTRY='"omarchy.network"' run release omarchy.network omarchy.weather before --from 0 --entry-env
check "the release: exit 0" "$?" 0
check "the bar copy has the saved settings" "$(q '.bar.layout.centerBegin[] | select(.id == "omarchy.network") | .showName')" false
check "the widget is there once" "$(count_id omarchy.network)" 1

echo "== settings: a save and a release at the same time never leave two copies"
twice=0
inside=0
for _ in 1 2 3 4 5 6 7 8; do
  fixture_b
  (BAR_FOLDER_ENTRY='"omarchy.network"' "$LAYOUT" release omarchy.network omarchy.weather before --from 0 --entry-env >/dev/null 2>&1 &
   payload '"omarchy.network"' '{"showName":true}' '{"showName":false}' | "$LAYOUT" settings omarchy.network --from 0 >/dev/null 2>&1 &
   wait)
  [[ $(count_id omarchy.network) == 1 ]] || twice=$((twice + 1))
  [[ $(q "$(in_folder centerEnd) | .widgets | index(\"omarchy.network\")") == null ]] || inside=$((inside + 1))
done
check "never two copies in 8 rounds" "$twice" 0
check "never left in the folder" "$inside" 0

echo "== settings: a save whose settings changed meanwhile changes nothing"
fixture_b
before=$(hash_cfg)
save omarchy.network 0 "$(payload '"omarchy.network"' '{"showName":false}' '{"showName":false,"compact":true}')"
check "left out (exit 75)" "$?" 75
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "no notification" "$(notified)" no
check "the journal says why" "$(journal 'changed in shell.json meanwhile')" 1

echo "== settings: a save of what is stored already writes nothing"
fixture_b
before=$(hash_cfg)
save omarchy.network 0 "$(payload '"omarchy.network"' '{"showName":true}' '{"showName":true}')"
check "exit 0" "$?" 0
check "shell.json not rewritten" "$(hash_cfg)" "$before"
check "no reload asked for" "$(reloaded)" no

echo "== settings: two copies of a widget (one per monitor) save the same settings"
fixture_d
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["vault","keys"]}')"
first=$?
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["vault","keys"]}')"
check "both: exit 0" "$first/$?" 0/0
check "saved once" "$(q "$(in_folder right) | [.widgets[] | objects | select(.items[0] == \"vault\")]")" '[{"id":"example.tray","items":["vault","keys"]}]'
before=$(hash_cfg)
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["vault","other"]}')"
check "other settings from the old view: left out (exit 75)" "$?" 75
check "shell.json unchanged" "$(hash_cfg)" "$before"

echo "== settings: an ambiguous tile changes nothing"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "$FOLDER", "widgets": ["example.plugins", $VAULT, $VAULT]}]}}}
EOF
before=$(hash_cfg)
save example.tray 0 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["x"]}')"
check "two equal tiles, neither at its place: left out (exit 75)" "$?" 75
check "shell.json unchanged" "$(hash_cfg)" "$before"
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"items":["x"]}')"
check "the one at its place: exit 0" "$?" 0
check "only that one changes" "$(q "$(in_folder right) | [.widgets[1].items[0], .widgets[2].items[0]]")" '["vault","x"]'

echo "== settings: saved settings never change which widget a tile is"
fixture_d
save example.tray 2 "$(payload "$VAULT" '{"items":["vault"]}' '{"id":"omarchy.lock","items":["x"]}')"
check "exit 0" "$?" 0
check "the tile stays an example.tray tile" "$(q "$(in_folder right) | .widgets[2]")" '{"id":"example.tray","items":["x"]}'
save example.tray 3 "$(payload '"example.tray"' '{"items":["dictation"]}' '{"id":"omarchy.lock","y":1}')"
check "a plain tile: exit 0" "$?" 0
check "its settings hold no id" "$(q "$(in_folder right) | [.widgets[3], .widgetSettings[\"example.tray\"]]")" '["example.tray",{"y":1}]'

echo "== settings: a hand-edited widgetSettings that is no object"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "$FOLDER", "widgets": ["example.display"], "widgetSettings": "broken"}]}}}
EOF
save example.display 0 "$(payload '"example.display"' '{}' '{"scale":2}')"
check "exit 0" "$?" 0
check "it becomes an object with the saved settings" "$(q "$(in_folder right) | .widgetSettings")" '{"example.display":{"scale":2}}'

echo "== settings: bad saves change nothing"
fixture_d
before=$(hash_cfg)
GOOD=$(payload '"example.tray"' '{"items":["dictation"]}' "$SAVED")
save example.tray 3 'not json'
check "invalid JSON refused" "$(refused $?)" yes
check "with a notification" "$(notified)" yes
save example.tray 3 "$GOOD$GOOD"
check "two payloads refused" "$(refused $?)" yes
save example.tray 3 "$(payload '"example.plugins"' '{}' '{"a":1}')"
check "a tile of another widget refused" "$(refused $?)" yes
save example.tray 1 "$(payload "$CLOUD" '{"items":["other"]}' '{"a":1}')"
check "a tile that contradicts its expected settings refused" "$(refused $?)" yes
save example.tray 3 '{"tile":"example.tray","expected":[],"values":{}}'
check "expected settings that are no object refused" "$(refused $?)" yes
save example.tray 3 '{"tile":"example.tray","expected":{},"values":"x"}'
check "new settings that are no object refused" "$(refused $?)" yes
printf '%s' "$GOOD" | "$LAYOUT" settings example.tray >/dev/null 2>&1
check "without --from refused" "$(refused $?)" yes
printf '%s' "$GOOD" | "$LAYOUT" settings example.tray --from 3 --entry-env >/dev/null 2>&1
check "with --entry-env refused" "$(refused $?)" yes
printf '' | "$LAYOUT" settings example.tray --from 3 "$GOOD" >/dev/null 2>&1
check "settings on the command line refused" "$(refused $?)" yes
big=$(head -c 1100000 /dev/zero | tr '\0' 'x')
save example.tray 3 "$(payload '"example.tray"' '{"items":["dictation"]}' "{\"blob\":\"$big\"}")"
check "more than 1 MiB refused" "$(refused $?)" yes
check "the journal names the limit" "$(journal 'larger than')" 1
check "shell.json unchanged" "$(hash_cfg)" "$before"
check "canary never logged" "$(journal "$CANARY")" 0
check "no temp files left" "$(stray_tmp)" 0

echo "== only the first folder entry is read and changed"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "example.one"}, {"id": "example.two"},
  {"id": "$FOLDER", "widgets": ["example.three"]},
  {"id": "$FOLDER", "widgets": ["example.three"], "widgetSettings": {"example.three": {"x": 1}}}]}}}
EOF
run absorb example.one
check "absorb: exit 0" "$?" 0
save example.three 0 "$(payload '"example.three"' '{}' '{"y":2}')"
check "settings: exit 0" "$?" 0
check "the first folder changes" "$(q '[.bar.layout.right[] | select(.id == "'"$FOLDER"'")][0] | [.widgets, .widgetSettings]')" '[["example.three","example.one"],{"example.three":{"y":2}}]'
check "the second stays as it was" "$(q '[.bar.layout.right[] | select(.id == "'"$FOLDER"'")][1] | [.widgets, .widgetSettings]')" '[["example.three"],{"example.three":{"x":1}}]'
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "example.one"}, "$FOLDER"]}}}
EOF
run absorb example.one
check "a folder entry written as a plain id takes a widget" "$(q '.bar.layout.right')" "[{\"id\":\"$FOLDER\",\"widgets\":[\"example.one\"]}]"

echo "== entries that equal the moved one stay on the bar"
write_config <<EOF
{"bar": {"layout": {"left": [{"id": "example.spacer"}], "right": [{"id": "example.spacer"},
  {"id": "$FOLDER", "widgets": ["example.spacer", {"id": "example.spacer"}]}]}}}
EOF
run release example.spacer
check "release: exit 0" "$?" 0
check "none is lost" "$(count_id example.spacer)" 4
run release-all
check "release-all: exit 0" "$?" 0
check "still none is lost" "$(count_id example.spacer)/$(q "$(in_folder right) | .widgets")" '4/[]'

write_config <<EOF
{"bar": {"layout": {"left": [{"id": "example.spacer"}], "right": [{"id": "example.spacer"}, {"id": "example.a"},
  {"id": "$FOLDER", "widgets": []}, {"id": "example.spacer"}, {"id": "example.b"}, {"id": "example.spacer"}]}}}
EOF
BAR_FOLDER_ENTRY='{"id":"example.spacer"}' run absorb example.spacer -1 --entry-env
check "absorb: exit 0" "$?" 0
check "of equal entries the one beside the folder goes in" "$(q '[.bar.layout.left, .bar.layout.right | [.[] | .id]]')" "[[\"example.spacer\"],[\"example.spacer\",\"example.a\",\"$FOLDER\",\"example.b\",\"example.spacer\"]]"

echo "== widgets and widgetSettings of a wrong type"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "example.one", "n": 1},
  {"id": "$FOLDER", "widgets": "Zq7", "widgetSettings": ["Zq7"]}]}}}
EOF
run absorb example.one
check "absorb: exit 0" "$?" 0
check "the widget is the only tile" "$(q "$(in_folder right) | [.widgets, .widgetSettings]")" '[["example.one"],{"example.one":{"n":1}}]'
# Short, as jq cuts long values off in its messages.
check "the odd value is in no argv and no log" "$(CANARY=Zq7 leaked)" 0
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "$FOLDER", "widgets": ["example.one"], "widgetSettings": "$CANARY"}]}}}
EOF
run release example.one
check "release: exit 0" "$?" 0
check "the widget is back on the bar" "$(q '[.bar.layout.right[] | .id]')" "[\"example.one\",\"$FOLDER\"]"
check "canary in no argv and no log" "$(leaked)" 0

echo "== jq's own messages stay out of the journal"
# shellcheck disable=SC2034 # the function taken from the script reads FOLDER_ID
filter() { (FOLDER_ID=$FOLDER; eval "$(sed -n '/^journal_lines() {/,/^}/p' "$LAYOUT")"; journal_lines); }
check "a message that quotes a value is replaced" "$(printf 'jq: error (at <stdin>:3): string ("%s") and array ([]) cannot be added\n' "$CANARY" | filter | grep -c -- "$CANARY")" 0
check "a full disk is named" "$(printf 'jq: error: writing output failed: No space left on device\n' | filter | grep -c 'No space left on device$')" 1
check "our own reason stays" "$(printf 'jq: error (at <stdin>:3): bar-folder: example.one is no longer on the bar\n' | filter | grep -c 'example.one is no longer on the bar$')" 1

echo "== a change that cannot be written is a failed one"
mkdir -p "$T/no-mv" "$T/no-mktemp" "$T/no-helper"
printf '#!/bin/bash\necho "mv: no" >&2\nexit 1\n' >"$T/no-mv/mv"
printf '#!/bin/bash\necho "mktemp: no" >&2\nexit 1\n' >"$T/no-mktemp/mktemp"
chmod +x "$T/no-mv/mv" "$T/no-mktemp/mktemp"
printf 'return 1\n' >"$T/no-helper/omarchy-shell-config"
for broken in no-mv no-mktemp no-helper; do
  fixture_b
  before=$(hash_cfg)
  PATH="$T/$broken:$PATH" run absorb omarchy.audio
  check "$broken: absorb fails" "$(refused $?)" yes
  check "$broken: it says so" "$(notified)" yes
  check "$broken: shell.json unchanged" "$(hash_cfg)" "$before"
  check "$broken: no temp files left" "$(stray_tmp)" 0
  reset_logs
  PATH="$T/$broken:$PATH" save omarchy.network 0 "$(payload '"omarchy.network"' '{"showName":true}' '{"showName":false}')"
  check "$broken: a saved setting counts as failed" "$?" 1
  check "$broken: shell.json unchanged" "$(hash_cfg)" "$before"
  check "$broken: no temp files left" "$(stray_tmp)" 0
done

echo "== custom modules: an anchor like any other, but no tile"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "my cmd", "exec": "date"}, {"id": "wetter_köln", "exec": "date"},
  {"id": "example.cmd", "type": "command"}, {"id": "$FOLDER", "widgets": ["example.one", "example.two"]}]}}}
EOF
run release example.one "my cmd" after
check "next to an id with a space: exit 0" "$?" 0
run release example.two "wetter_köln" after
check "next to an id with an umlaut: exit 0" "$?" 0
check "both land there" "$(q '[.bar.layout.right[:4][] | .id]')" '["my cmd","example.one","wetter_köln","example.two"]'
before=$(hash_cfg)
BAR_FOLDER_ENTRY='{"id":"example.cmd","type":"command"}' run absorb example.cmd -1 --entry-env
check "a custom module cannot go in" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
write_config <<EOF
{"bar": {"layout": {"left": [{"id": "note $CANARY", "exec": "date"}], "right": [{"id": "$FOLDER", "widgets": ["example.one", "example.two"]}]}}}
EOF
BAR_FOLDER_ANCHOR="note $CANARY" run release example.one "" before
check "an id sent in the environment: exit 0" "$?" 0
check "the tile lands next to it" "$(q '[.bar.layout.left[] | .id]')" "[\"example.one\",\"note $CANARY\"]"
check "and it is in no argv and no log" "$(leaked)" 0
BAR_FOLDER_ANCHOR="note $CANARY" run release example.two example.one after
check "one on the command line goes first" "$(q '[.bar.layout.left[] | .id]')" "[\"example.one\",\"example.two\",\"note $CANARY\"]"

echo "== widgets that work only on the bar"
# A third-party menu, with an ordinary plugin beside it. Whether a built-in is
# one of them depends on the Omarchy version, so stand-ins are used for those.
PLUGINS="$HOME/.config/omarchy/plugins"
mkdir -p "$PLUGINS/menu" "$PLUGINS/plain" "$T/omarchy/shell/plugins/updates" "$T/omarchy/shell/plugins/sound"
manifest() { printf '{"schemaVersion":1,"id":"%s","name":"N","version":"1","kinds":["bar-widget"%s],"entryPoints":{"barWidget":"W.qml"%s}}' "$1" "${2:+,\"$2\"}" "${2:+,\"$2\":\"P.qml\"}"; }
manifest example.menu menu >"$PLUGINS/menu/manifest.json"
manifest example.plain >"$PLUGINS/plain/manifest.json"
manifest omarchy.updates service >"$T/omarchy/shell/plugins/updates/manifest.json"
manifest omarchy.sound >"$T/omarchy/shell/plugins/sound/manifest.json"
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "example.menu"}, {"id": "example.plain"}, {"id": "omarchy.updates"}, {"id": "omarchy.sound"},
  {"id": "$FOLDER", "widgets": []}]}}}
EOF
before=$(hash_cfg)
for id in example.menu omarchy.updates; do
  reset_logs
  OMARCHY_PATH="$T/omarchy" run absorb "$id"
  check "$id: exit 66" "$?" 66
  check "$id: the notification says why" "$(tr '\0' '\n' <"$T/notify-send.log" | grep -c "^$id works only on the bar")" 1
  check "$id: the journal too" "$(journal "$id works only on the bar")" 1
done
OMARCHY_PATH="$T/nowhere" run absorb example.plain
check "nobody can tell without the built-in plugins: refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
for id in example.plain omarchy.sound; do
  OMARCHY_PATH="$T/omarchy" run absorb "$id"
  check "$id goes in" "$?" 0
done
check "both are inside" "$(q "$(in_folder right) | .widgets")" '["example.plain","omarchy.sound"]'
rm -r "$PLUGINS"

echo "== put-back: the folder icon was pulled off the bar"
HOST='{"id":"'"$FOLDER"'","widgets":["example.one",{"id":"example.two","n":1},"builtin.notifications"],"widgetSettings":{"example.one":{"note":"'"$CANARY"'"}}}'
write_config <<EOF
{"bar": {"layout": {"right": [{"id": "omarchy.audio"}, $HOST, {"id": "omarchy.clock"}]}}}
EOF
BAR_FOLDER_ENTRY=$HOST run put-back right 1 1 &
pid=$!
sleep 0.6
check "it waits for the bar" "$(q '.bar.layout.right | length')" 3
"$REAL_JQ" 'del(.bar.layout.right[1])' "$CFG" >"$T/next.json" && mv "$T/next.json" "$CFG"
wait "$pid"
check "exit 0" "$?" 0
check "the widgets take the folder's place" "$(q '[.bar.layout.right[] | .id]')" '["omarchy.audio","example.one","example.two","omarchy.clock"]'
check "with their settings" "$(q '[.bar.layout.right[1].note, .bar.layout.right[2].n]')" "[\"$CANARY\",1]"
check "canary in no argv and no log" "$(leaked)" 0
write_config <<EOF
{"bar": {"layout": {"left": [{"id": "$FOLDER", "widgets": ["example.three"]}], "right": [{"id": "omarchy.audio"}]}}}
EOF
BAR_FOLDER_ENTRY=$HOST run put-back right 5 2
check "one of two folders was pulled off: exit 0" "$?" 0
check "its widgets are back, the other folder keeps its own" "$(q '[.bar.layout.right[] | .id]')/$(q "$(in_folder left) | .widgets")" '["omarchy.audio","example.one","example.two"]/["example.three"]'
# The folder comes back while put-back waits for another change to end. The
# lock is this shell's, so the command must not inherit it.
printf '{"bar": {"layout": {"right": [{"id": "omarchy.audio"}]}}}\n' | write_config
exec 8<"$HOME/.config/omarchy"
flock 8
BAR_FOLDER_ENTRY=$HOST run put-back right 1 1 8<&- &
pid=$!
for ((i = 0; i < 100; i++)); do
  if grep -qa 'folder_count < ' "$T/argv.log" 2>/dev/null; then break; fi
  sleep 0.05
done
sleep 0.4
"$REAL_JQ" ".bar.layout.right += [$HOST]" "$CFG" >"$T/next.json" && mv "$T/next.json" "$CFG"
before=$(hash_cfg)
flock -u 8
exec 8<&-
wait "$pid"
check "the folder is on the bar again by then: refused" "$(refused $?)" yes
check "its widgets are not there twice" "$(hash_cfg)" "$before"
check "the journal says so" "$(journal 'the folder is on the bar again')" 1
write_config <<EOF
{"bar": {"layout": {"left": [{"id": "$FOLDER", "widgets": ["example.three"]}], "right": [{"id": "omarchy.audio"}]}}}
EOF
before=$(hash_cfg)
BAR_FOLDER_ENTRY='{"id":"example.other","widgets":["example.one"]}' run put-back right 0 2
check "an entry of another widget is refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY=$HOST run put-back nowhere 0 2
check "an unknown section is refused" "$(refused $?)" yes
BAR_FOLDER_ENTRY=$HOST run put-back right 0
check "without the count it is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
reset_logs
PATH="$T/no-mv:$PATH" BAR_FOLDER_ENTRY=$HOST run put-back right 0 2
check "its icons cannot be put back: it fails" "$(refused $?)" yes
check "the notification does not call that nothing" "$(tr '\0' '\n' <"$T/notify-send.log" | grep -c "its icons could not be put back" || true)/$(tr '\0' '\n' <"$T/notify-send.log" | grep -c "Nothing was changed" || true)" 1/0
check "the journal does not list the folder's contents" "$(journal 'was inside:')" 0
check "canary in no argv and no log" "$(leaked)" 0

echo "== a private recovery file, also for folders too large for the environment"
export XDG_STATE_HOME="$T/state with spaces"
state=$XDG_STATE_HOME/omarchy/bar-folder
umask 0022
ticket=$("$LAYOUT" reserve)
check "a fresh file for a drag" "$(if [[ $ticket =~ ^entry-[a-zA-Z0-9]{12}\.json$ ]]; then echo yes; fi)" yes
if [[ -n $ticket && -f $state/$ticket ]]; then
  check "private from the start" "$(stat -c %a "$state")/$(stat -c %a "$state/$ticket")" 700/600
  other=$("$LAYOUT" reserve)
  check "another folder gets its own copy" "$(if [[ $other != "$ticket" && -f $state/$other ]]; then echo yes; fi)" yes
  run discard "$other"
  check "an unused reservation is released" "$(if [[ ! -e $state/$other ]]; then echo yes; fi)" yes
  printf '%s' "$HOST" | "$REAL_JQ" -c --arg token "$CANARY" '.labels = {"example.one": $token} | .columns = 4 | .widgets[1].text = ("x" * 2000000)' >"$state/$ticket"
  backup=$(sha256sum <"$state/$ticket")
  printf '{"bar":{"layout":{"right":[{"id":"omarchy.clock"}]}}}\n' | write_config
  before=$(hash_cfg)
  PATH="$T/no-mv:$PATH" run put-back right 0 1 "$ticket"
  check "a failed restore is reported" "$(refused $?) / $(notified)" 'yes / yes'
  check "a failed restore leaves the copy intact" "$(sha256sum <"$state/$ticket")" "$backup"
  check "a failed restore does not change the layout" "$(hash_cfg)" "$before"
  check "a failed restore names no tiles in the journal" "$(journal 'example.one')" 0
  check "no label or setting leaked on failure" "$(leaked)" 0
  run discard "$ticket"
  check "cleanup never removes a nonempty copy" "$(sha256sum <"$state/$ticket")" "$backup"
  ln -s "$ticket" "$state/entry-123456789012.json"
  run put-back right 0 1 entry-123456789012.json
  check "a symlink is refused" "$(refused $?)" yes
  run put-back right 0 1 "../bar-folder/$ticket"
  check "paths are refused" "$(refused $?)" yes
  chmod 644 "$state/$ticket"
  run put-back right 0 1 "$ticket"
  check "a public copy is refused" "$(refused $?)" yes
  chmod 600 "$state/$ticket"
  check "the layout is still untouched" "$(hash_cfg)" "$before"
  run put-back right 0 1 "$ticket"
  check "recovering without any entry in the environment" "$?" 0
  check "large settings and duplicate-safe order" "$(q '[.bar.layout.right[] | [.id, (.text | length)]]')" '[["example.one",0],["example.two",2000000],["omarchy.clock",0]]'
  check "folder-only fields are still recoverable" "$(sha256sum <"$state/$ticket")" "$backup"
  check "no label or setting leaked" "$(leaked)" 0
fi
# What a new folder below $1/omarchy gets from it: its mode and that of the file.
modes_below() {
  local file
  file=$(XDG_STATE_HOME=$1 "$LAYOUT" reserve) || { echo refused; return; }
  echo "$(stat -c %a "$1/omarchy/bar-folder")/$(stat -c %a "$1/omarchy/bar-folder/$file")"
}
mkdir -p "$T/setgid-state/omarchy" "$T/acl-state/omarchy"
chmod g+s "$T/setgid-state/omarchy"
check "an inherited setgid bit does not matter" "$(modes_below "$T/setgid-state")" 2700/600
if setfacl -d -m u::rwx,g::rx,o::rx "$T/acl-state/omarchy" 2>/dev/null; then
  check "private below a folder with a default ACL" "$(modes_below "$T/acl-state")" 700/600
else
  echo "skip private below a folder with a default ACL (needs setfacl)"
fi
bad_state=$T/wrong-state
mkdir -p "$bad_state/omarchy/bar-folder"
XDG_STATE_HOME=$bad_state run reserve
check "an existing nonprivate folder is refused" "$(refused $?)" yes
chmod 2770 "$bad_state/omarchy/bar-folder"
XDG_STATE_HOME=$bad_state run reserve
check "one shared with a group is refused" "$(refused $?)" yes
XDG_STATE_HOME=relative run reserve
check "a relative state path is refused" "$(refused $?)" yes

echo "== an entry longer than one variable may be comes in pieces"
LONG=$(head -c 250000 /dev/zero | tr '\0' x)
ENTRY='{"id":"example.one","text":"'"$LONG"'","note":"'"$CANARY"'"}'
in_pieces() { BAR_FOLDER_ENTRY=${1:0:120000} BAR_FOLDER_ENTRY_2=${1:120000:120000} BAR_FOLDER_ENTRY_3=${1:240000} run "${@:2}"; }
printf '{"bar": {"layout": {"right": [%s, {"id": "%s", "widgets": ["example.one"]}]}}}\n' "$ENTRY" "$FOLDER" | write_config
before=$(hash_cfg)
BAR_FOLDER_ENTRY=${ENTRY:0:120000} BAR_FOLDER_ENTRY_3=${ENTRY:240000} run absorb example.one -1 --entry-env
check "with a piece missing it is refused" "$(refused $?)" yes
check "shell.json unchanged" "$(hash_cfg)" "$before"
in_pieces "$ENTRY" absorb example.one -1 --entry-env
check "into the folder: exit 0" "$?" 0
check "with all of its settings" "$(q "$(in_folder right) | .widgets[1] | [.id, (.text | length), .note]")" "[\"example.one\",250000,\"$CANARY\"]"
in_pieces "$ENTRY" reorder example.one 0 --from 1 --entry-env
check "to the front: exit 0" "$?" 0
in_pieces "$ENTRY" release example.one --from 0 --entry-env
check "back to the bar: exit 0" "$?" 0
check "with all of them again" "$(q '.bar.layout.right[0] | [.id, (.text | length), .note]')" "[\"example.one\",250000,\"$CANARY\"]"
check "the tile with the same id stays" "$(q "$(in_folder right) | .widgets")" '["example.one"]'
printf '{"bar": {"layout": {"right": [{"id": "omarchy.audio"}]}}}\n' | write_config
in_pieces '{"id":"'"$FOLDER"'","widgets":['"$ENTRY"']}' put-back right 0 1
check "the folder off the bar: exit 0" "$?" 0
check "its widget is back with all of them" "$(q '.bar.layout.right[0] | [.id, (.text | length), .note]')" "[\"example.one\",250000,\"$CANARY\"]"
check "canary in no argv and no log" "$(leaked)" 0
check "no temp files left" "$(stray_tmp)" 0
wait "$stays_pid"
check "while the folder stays it gives up, on purpose" "$?" 75
check "and changes nothing" "$(sha256sum <"$T/home2/.config/omarchy/shell.json")" "$stays_before"

echo "passed=$pass failed=$failn"
[[ $failn -eq 0 ]]
