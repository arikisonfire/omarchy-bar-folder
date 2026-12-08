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

T=$(mktemp -d "${TMPDIR:-/tmp}/bar-folder-test.XXXXXX")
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
run() { "$LAYOUT" "$@" >/dev/null 2>&1; local rc=$?; sleep 0.2; return $rc; }
reset_logs() { rm -f "$T/argv.log" "$T/notify-send.log" "$T/logger.log" "$T/omarchy-shell.log"; }
leaked() { cat "$T/argv.log" "$T/logger.log" 2>/dev/null | tr '\0' '\n' | grep -c -- "$CANARY"; }
notified() { if [[ -s $T/notify-send.log ]]; then echo yes; else echo no; fi; }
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
run absorb example.tray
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
  printf '%s' "$3" | "$LAYOUT" settings "$1" --from "$2" >/dev/null 2>&1
  local rc=$?
  sleep 0.2
  return $rc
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

echo "passed=$pass failed=$failn"
[[ $failn -eq 0 ]]
