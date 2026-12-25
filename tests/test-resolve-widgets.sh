#!/bin/bash
# Tests for resolve-widgets.sh: Bar Folder must load exactly the widgets the
# shell's plugin registry would load, from crafted plugins in a throwaway HOME,
# and must put nothing from shell.json or about the installed plugins on a
# command line. First-party manifests come from $OMARCHY_PATH (default
# /usr/share/omarchy).
#
# The resolver runs with a PATH that holds only shims for the commands it
# uses (jq, find, sort). Each shim records its arguments, so canaries from
# shell.json, a plugin folder name and a folder id can be checked against
# everything other local accounts could read in /proc/<pid>/cmdline. A command
# without a shim is not found, so none can run unrecorded.
#
# Usage: tests/test-resolve-widgets.sh
set -u
unset BASH_ENV

HERE=$(cd "$(dirname "$0")" && pwd)
RESOLVE="$HERE/../resolve-widgets.sh"
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"
[[ -d $OMARCHY_PATH/shell/plugins ]] || { echo "no first-party plugins in $OMARCHY_PATH" >&2; exit 2; }
type -P jq >/dev/null || { echo "jq not found" >&2; exit 2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/bar-folder-resolve.XXXXXX")
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
P="$HOME/.config/omarchy/plugins"
CFG="$HOME/.config/omarchy/shell.json"
SECRET="CANARY-SECRET-4d1e"

mkdir -p "$T/bin"
for tool in jq find sort; do
  real=$(type -P "$tool") || { echo "$tool not found" >&2; exit 2; }
  cat >"$T/bin/$tool" <<EOF
#!/bin/bash
printf '%s\0' $tool "\$@" >>"$T/argv.log"
exec "$real" "\$@"
EOF
  chmod +x "$T/bin/$tool"
done

# resolve <json array of ids> [args...]: the resolver's output, run the way
# Bar Folder runs it, with the ids in its environment.
resolve() {
  local ids=$1
  shift
  PATH="$T/bin" BAR_FOLDER_WIDGETS="$ids" "$BASH" "$RESOLVE" "$@" 2>>"$T/stderr.log"
}

plugin() {
  mkdir -p "$P/$1"
  printf '%s\n' "$2" >"$P/$1/manifest.json"
  : >"$P/$1/Widget.qml"
}
widget() { printf '{"schemaVersion":1,"id":"%s","name":"N","version":"1","kinds":["bar-widget"],"entryPoints":{"barWidget":"Widget.qml"}%s}' "$1" "${2:-}"; }

plugin good "$(widget test.good ',"barWidget":{"defaultSection":"right"}')"
plugin traysection "$(widget test.traysection ',"barWidget":{"defaultSection":"tray"}')"
plugin badsection "$(widget test.badsection ',"barWidget":{"defaultSection":"middle"}')"
plugin nullsection "$(widget test.nullsection ',"barWidget":{"defaultSection":null}')"
plugin spoof "$(widget omarchy.network)"
plugin reserved "$(widget omarchy.not-a-builtin)"
plugin slash "$(widget test/slash)"
plugin escape '{"schemaVersion":1,"id":"test.escape","name":"N","version":"1","kinds":["bar-widget"],"entryPoints":{"barWidget":"../escape.qml"}}'
plugin encoded '{"schemaVersion":1,"id":"test.encoded","name":"N","version":"1","kinds":["bar-widget"],"entryPoints":{"barWidget":"%2e%2e/escape.qml"}}'
plugin disabled "$(widget test.disabled)"
plugin noschema '{"id":"test.noschema","name":"N","version":"1","kinds":["bar-widget"],"entryPoints":{"barWidget":"Widget.qml"}}'
plugin audioclone "$(widget test.audioclone ',"omarchy":{"clonedFrom":"omarchy.audio"}')"
plugin netclone "$(widget test.netclone ',"omarchy":{"clonedFrom":"omarchy.network"}')"
# Names another third-party plugin as its source and is enabled: still no
# takeover of that plugin's tile and settings.
plugin thirdclone "$(widget test.thirdclone ',"omarchy":{"clonedFrom":"test.good"}')"
# Manifests JSON.parse refuses, although jq reads them.
plugin nan "$(widget test.nan ',"x":nan')"
plugin infinity "$(widget test.infinity ',"x":-Infinity')"
plugin leadingzero "$(widget test.leadingzero ',"x":01')"
plugin halfnumber "$(widget test.halfnumber ',"x":.5')"
plugin trailing "$(widget test.trailing) x"
plugin twovalues "$(widget test.twovalues) {}"
# Strings that merely contain such words are fine, and so is a leading byte
# order mark, which the registry trims away.
plugin wordy "$(widget test.wordy ',"description":"NaN, Infinity, 01 and \"nan\" in text","n":-0.5E-3')"
plugin bom $'\xef\xbb\xbf'"$(widget test.bom)"
# Two folders with one id: the registry keeps the later valid manifest.
plugin dup-a "$(widget test.dup)"
plugin dup-b '{"schemaVersion":1,"id":"test.dup","name":"N","version":"1","kinds":["panel"],"entryPoints":{"panel":"Widget.qml"}}'
plugin same-a "$(widget test.same)"
plugin same-b "$(widget test.same)"
plugin canary-folder-4d1e "$(widget test.canary4d1e)"
# What the registry refuses besides: reserved ids, control characters and
# backslashes, in an id or in any entry point.
plugin reservedid "$(widget constructor)"
plugin reservedproto "$(widget prototype)"
plugin controlid "$(widget 'test.control\u0007id')"
plugin controlentry '{"schemaVersion":1,"id":"test.controlentry","name":"N","version":"1","kinds":["bar-widget"],"entryPoints":{"barWidget":"Wid\nget.qml"}}'
plugin backslash '{"schemaVersion":1,"id":"test.backslash","name":"N","version":"1","kinds":["bar-widget","service"],"entryPoints":{"barWidget":"Widget.qml","service":"a\\b.qml"}}'
# A plugin folder with a line break in its name is skipped.
plugin $'new\nline' "$(widget test.newline)"
# A manifest with NULs, which separate the manifests on their way to jq, must
# not pass for several: here for a first-party one from another folder.
plugin nul '{}'
printf '%s\0firstparty\0/forged\0%s' "$(widget test.nul)" "$(widget omarchy.forged)" >"$P/nul/manifest.json"
printf '\0firstparty\0/forged\0%s\0' "$(widget omarchy.forged)" >"$P/nul/other.manifest.json"
# A plugin that is a whole bar too counts only while it is the bar in use.
plugin otherbar '{"schemaVersion":1,"id":"test.otherbar","name":"N","version":"1","kinds":["bar","bar-widget"],"entryPoints":{"bar":"Widget.qml","barWidget":"Widget.qml"}}'
# One with an overlay of its own, which only the shell can open.
plugin overlay '{"schemaVersion":1,"id":"test.overlay","name":"N","version":"1","kinds":["bar-widget","overlay"],"entryPoints":{"barWidget":"Widget.qml","overlay":"Widget.qml"}}'

mkdir -p "$HOME/.config/omarchy"
cat >"$CFG" <<EOF
{"disabledPlugins": ["test.disabled"],
 "bar": {"layout": {"right": [
   {"id": "test.netclone"},
   {"id": "test.thirdclone", "token": "$SECRET"},
   {"id": "io.github.arikisonfire.bar-folder", "widgets": ["test.canary4d1e"],
    "widgetSettings": {"test.canary4d1e": {"password": "$SECRET"}}}]}}}
EOF

cp "$CFG" "$T/shell.json.first"
result=$(resolve '["test.good","test.traysection","test.badsection","test.nullsection","omarchy.network",
  "omarchy.not-a-builtin","test/slash","test.escape","test.encoded","test.disabled","test.noschema","omarchy.audio",
  "test.nan","test.infinity","test.leadingzero","test.halfnumber","test.trailing","test.twovalues","test.wordy","test.bom",
  "test.dup","test.same","test.canary4d1e",
  "constructor","prototype","test.controlentry","test.backslash","test.newline","test.otherbar","test.overlay","test.nul","omarchy.forged",
  "builtin.notifications","io.github.arikisonfire.bar-folder"]')

pass=0
failn=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; failn=$((failn + 1)); }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1"; echo "       want: $3"; echo "       got:  $2"; fi; }
expect() {
  local got
  got=$(jq -r --arg id "$1" '.[] | select(.id == $id) | if .builtin then "builtin" elif .url == "" then "refused" else .pluginId end' <<<"$result")
  check "$1 -> $2" "$got" "$2"
}

echo "== the registry's rules"
expect test.good test.good
expect test.traysection test.traysection
expect test.badsection refused
expect test.nullsection refused
expect omarchy.not-a-builtin refused
expect test/slash refused
expect test.escape refused
expect test.disabled refused
expect test.noschema refused
expect builtin.notifications builtin
expect io.github.arikisonfire.bar-folder refused
expect constructor refused
expect prototype refused
expect test.controlentry refused
expect test.backslash refused
expect test.newline refused
expect test.nul refused
expect omarchy.forged refused
expect test.otherbar refused
expect test.overlay test.overlay
check "a control character in an id is refused" "$(resolve '["test.control\u0007id"]' | jq -r '.[0].url')" ""
# An enabled clone (in the layout) stands in for the built-in; one that is
# not enabled does not, and a third-party plugin never takes a built-in id.
expect omarchy.network test.netclone
expect omarchy.audio omarchy.audio
# The encoded path stays inside the plugin: "%2e%2e" is a folder name there.
encoded=$(jq -r '.[] | select(.id == "test.encoded") | .url' <<<"$result")
check "test.encoded stays inside its folder" "$([[ $encoded == *"/encoded/%252e%252e/escape.qml" ]] && echo yes || echo "$encoded")" yes

echo "== clones only stand in for built-ins"
expect test.good test.good

echo "== what the folder needs to know about a plugin"
about() { jq -c --arg id "$1" '.[] | select(.id == $id) | [.firstParty, .clonedFrom, .loader]' <<<"$result"; }
parts() { jq -c --arg id "$1" '.[] | select(.id == $id) | [(.serviceUrl, .panelUrl | sub(".*/plugins/"; "")), .keepLoaded, .barOnly]' <<<"$2"; }
check "a third-party plugin" "$(about test.good)" '[false,"",false]'
check "one with an overlay of its own" "$(about test.overlay)" '[false,"",true]'
check "a built-in" "$(about omarchy.audio)" '[true,"",false]'
check "the clone of a built-in" "$(about omarchy.network)" '[false,"omarchy.network",false]'
check "naming a third-party source gives no rights" "$(resolve '["test.thirdclone"]' | jq -c '.[0].clonedFrom')" '""'

echo "== what a plugin has besides its widget"
entry() { printf '"%s":"%s.qml"' "$1" "$2"; }
several() { # <id> <keepLoaded> <kind>...
  local id=$1 keep=$2 kinds='"bar-widget"' entries kind
  entries=$(entry barWidget Widget)
  shift 2
  for kind in "$@"; do kinds+=",\"$kind\""; entries+=",$(entry "$kind" "$kind")"; done
  printf '{"schemaVersion":1,"id":"%s","name":"N","version":"1","keepLoaded":%s,"kinds":[%s],"entryPoints":{%s},"__isFirstParty":true,"__hostCapabilities":["x"],"__sourceDir":"/elsewhere"}' "$id" "$keep" "$kinds" "$entries"
}
plugin with-service "$(several test.with-service false service)"
plugin with-kept-service "$(several test.with-kept-service true service)"
plugin with-panel "$(several test.with-panel false panel)"
plugin with-both "$(several test.with-both true service overlay)"
plugin with-panel-and-overlay "$(several test.with-panel-and-overlay false overlay panel)"
plugin with-menu "$(several test.with-menu true menu)"
ids='["test.good","test.with-service","test.with-kept-service","test.with-panel","test.with-both","test.with-panel-and-overlay","test.with-menu","omarchy.audio","omarchy.media"]'
hosted=$(resolve "$ids")
check "nothing" "$(parts test.good "$hosted")" '["","",false,false]'
check "a service" "$(parts test.with-service "$hosted")" '["with-service/service.qml","",false,false]'
check "a service that stays through a plugin reload" "$(parts test.with-kept-service "$hosted")" '["with-kept-service/service.qml","",true,false]'
check "a panel" "$(parts test.with-panel "$hosted")" '["","with-panel/panel.qml",false,false]'
check "a service and an overlay" "$(parts test.with-both "$hosted")" '["with-both/service.qml","with-both/overlay.qml",true,false]'
check "of a panel and an overlay the shell loads the panel" "$(parts test.with-panel-and-overlay "$hosted")" '["","with-panel-and-overlay/panel.qml",false,false]'
check "a menu needs the shell's list of apps" "$(parts test.with-menu "$hosted")" '["","",true,true]'
check "a built-in without a service of its own" "$(parts omarchy.audio "$hosted")" '["","",false,false]'
own_service=$(find "$OMARCHY_PATH/shell/plugins" -mindepth 2 -maxdepth 3 -name '*manifest.json' -exec cat {} + |
  jq -s 'any(.[]; .id == "omarchy.media" and (.kinds | index("service") != null) and (.kinds | index("bar-widget") != null))')
check "a built-in with one works only on the bar" "$(parts omarchy.media "$hosted" | jq -c '.[3]')" "$own_service"
check "the manifest is the one the shell hands out" \
  "$(jq -c --arg dir "$P/with-service" '.[] | select(.id == "test.with-service") | .manifest | [.id, .__sourceDir == $dir, has("__isFirstParty"), has("__hostCapabilities")]' <<<"$hosted")" \
  '["test.with-service",true,false,false]'
check "no manifest without a part to run" "$(jq -c '[.[] | select(.id == "test.good" or .id == "omarchy.media") | .manifest]' <<<"$hosted")" '[null,null]'
printf '{"plugins": [{"id": "test.with-both"}, {"id": "test.with-menu"}], "bar": {"layout": {"left": [{"id": "test.with-panel"}, "test.with-service"]}}}\n' >"$CFG"
hosted=$(resolve "$ids")
check "what is in plugins runs in the shell" "$(parts test.with-both "$hosted")$(parts test.with-menu "$hosted")" '["","",true,false]["","",true,false]'
check "and so does what is on the bar" "$(parts test.with-panel "$hosted")$(parts test.with-service "$hosted")" '["","",false,false]["","",false,false]'
leaving=$(BAR_FOLDER_LEAVING=test.with-panel resolve "$ids")
check "a widget about to leave the bar" "$(parts test.with-panel "$leaving")$(parts test.with-service "$leaving")" '["","with-panel/panel.qml",false,false]["","",false,false]'
printf '{"bar": {"layout": {"left": [{"id": "test.with-menu"}], "right": [{"id": "test.with-menu"}]}}}\n' >"$CFG"
check "one of two leaves: the other still enables the plugin" "$(parts test.with-menu "$(BAR_FOLDER_LEAVING=test.with-menu resolve "$ids")")" '["","",true,false]'
printf '{"bar": {"layout": {"left": [{"id": "test.with-menu"}]}}}\n' >"$CFG"
check "the only one leaves" "$(parts test.with-menu "$(BAR_FOLDER_LEAVING=test.with-menu resolve "$ids")")" '["","",true,true]'
cp "$T/shell.json.first" "$CFG"

echo "== manifests JSON.parse would refuse"
expect test.nan refused
expect test.infinity refused
expect test.leadingzero refused
expect test.halfnumber refused
expect test.trailing refused
expect test.twovalues refused
expect test.wordy test.wordy
expect test.bom test.bom

echo "== one id in two folders: the later valid manifest wins"
expect test.dup refused
same=$(jq -r '.[] | select(.id == "test.same") | .url' <<<"$result")
check "test.same comes from the later folder" "$([[ $same == */same-b/Widget.qml ]] && echo yes || echo "$same")" yes

echo "== the folder's ids come only from the environment"
expect test.canary4d1e test.canary4d1e
check "ids on the command line are ignored" "$(resolve '' test.good | jq -c .)" "[]"
check "a list that is not JSON resolves to nothing" "$(resolve 'test.good' | jq -c .)" "[]"
check "a list that is no array resolves to nothing" "$(resolve '{"a":"test.good"}' | jq -c .)" "[]"

echo "== the bar in use counts as a plugin"
cp "$CFG" "$T/shell.json.saved"
printf '{"bar": {"id": "test.otherbar"}}\n' >"$CFG"
check "the bar in use is not refused" "$(resolve '["test.otherbar"]' | jq -r '.[0].url | endswith("/otherbar/Widget.qml")')" true

echo "== with a broken shell.json nobody knows which plugins are disabled"
answer() { local out rc=0; out=$(resolve '["test.good"]') || rc=$?; echo "$((rc != 0))/$out"; }
printf '{"disabledPlugins": ["test.good"]} {}\n' >"$CFG"
check "two JSON values: no answer" "$(answer)" "1/"
printf '{"disabledPlugins": ["test.good"]\n' >"$CFG"
check "cut-off JSON: no answer" "$(answer)" "1/"
printf '["test.good"]\n' >"$CFG"
check "no object: no answer" "$(answer)" "1/"
printf '\n' >"$CFG"
check "an empty file is an empty config, as for the shell" "$(resolve '["test.good"]' | jq -r '.[0].pluginId')" test.good
rm "$CFG"
check "and so is a missing one" "$(resolve '["test.good"]' | jq -r '.[0].pluginId')" test.good
cp "$T/shell.json.saved" "$CFG"

echo "== without the built-in plugins nobody knows what a clone stands in for"
# The clone of the lock screen, with a widget and a service of its own: Bar
# Folder never runs that service.
plugin lockclone '{"schemaVersion":1,"id":"test.lockclone","name":"N","version":"1","kinds":["bar-widget","service"],"entryPoints":{"barWidget":"Widget.qml","service":"Service.qml"},"omarchy":{"clonedFrom":"omarchy.lock"}}'
check "a clone of the lock screen: its service is not run here" "$(resolve '["test.lockclone"]' | jq -c '.[0] | [.clonedFrom, .serviceUrl, .manifest, .barOnly]')" '["omarchy.lock","",null,true]'
answer() { local out rc=0; out=$(resolve '["test.lockclone","omarchy.audio"]') || rc=$?; echo "$((rc != 0))/$out"; }
mkdir -p "$T/empty/shell/plugins"
check "no Omarchy there: no answer" "$(OMARCHY_PATH=$T/nowhere answer)" "1/"
check "no built-in plugin there: no answer" "$(OMARCHY_PATH=$T/empty answer)" "1/"
mv "$T/bin/find" "$T/find.saved"
printf '#!/bin/bash\n"%s" "$@"\nexit 1\n' "$T/find.saved" >"$T/bin/find"
chmod +x "$T/bin/find"
check "find cannot read all of them: no answer" "$(answer)" "1/"
mv "$T/find.saved" "$T/bin/find"
for tool in find sort; do
  mv "$T/bin/$tool" "$T/$tool.saved"
  printf '#!/bin/bash\nexit 1\n' >"$T/bin/$tool"
  chmod +x "$T/bin/$tool"
  check "$tool fails: no answer" "$(answer)" "1/"
  mv "$T/$tool.saved" "$T/bin/$tool"
done

echo "== nothing private on a command line"
commands=$(tr '\0' '\n' <"$T/argv.log" | grep -cx jq || true)
check "the shims recorded the resolver's jq runs" "$([[ $commands -gt 0 ]] && echo yes || echo no)" yes
leaks=$(tr '\0' '\n' <"$T/argv.log" | grep -c -e "$SECRET" -e "canary-folder-4d1e" -e "test.canary4d1e" -e "$P" || true)
check "no setting, plugin folder or folder id in any argument" "$leaks" 0
check "no command missing from the shims" "$(grep -c "command not found" "$T/stderr.log" 2>/dev/null || true)" 0

echo "passed=$pass failed=$failn"
[[ $failn -eq 0 ]]
