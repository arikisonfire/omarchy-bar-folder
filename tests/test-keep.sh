#!/bin/bash
# Exercise the release boundary in Quickshell, with disposable state only.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
omarchy=${OMARCHY_PATH:-/usr/share/omarchy}
config=$(mktemp -d)
trap 'rm -rf -- "$config"' EXIT
cp -r -- "$repo"/*.qml "$repo/lib" "$repo/layout.sh" "$config/"
mkdir "$config/tests"
# Keep both the test and its parent import inside Quickshell's config root.
cp -- "$repo/tests/keep.qml" "$config/tests/Keep.qml"
printf 'import "tests"\nKeep {}\n' >"$config/shell.qml"
ln -s -- "$omarchy/shell/Commons" "$config/Commons"
ln -s -- "$omarchy/shell/Ui" "$config/Ui"
# KeyboardPanel needs a Wayland display even when it stays closed.
: "${WAYLAND_DISPLAY:?run this test in a Wayland session}"
if [[ $WAYLAND_DISPLAY != /* ]]; then export WAYLAND_DISPLAY="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"; fi
export HOME="$config/home" XDG_RUNTIME_DIR="$config/runtime" PATH="$config/bin:$PATH"
mkdir -m 700 "$HOME" "$XDG_RUNTIME_DIR" "$config/bin" "$HOME/.config" "$HOME/.config/omarchy"
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
for tool in logger notify-send omarchy-shell; do
  printf '#!/bin/bash\nprintf "%%s\\n" "$@" >>"$HOME/calls"\n' >"$config/bin/$tool"
done
printf '#!/bin/bash\necho "[]"\n' >"$config/resolve-widgets.sh"
chmod +x "$config/bin/"* "$config/resolve-widgets.sh"
layout=$HOME/.config/omarchy/shell.json
for scenario in normal builtin saving blocked occupied; do
  export XDG_STATE_HOME="$HOME/state $scenario" SCENARIO=$scenario
  dir=$XDG_STATE_HOME/omarchy/bar-folder
  if [[ $scenario == blocked ]]; then mkdir -p "$dir"; chmod 755 "$dir"; fi
  printf '{"version":1,"bar":{"layout":{"right":[]}}}\n' >"$layout"
  log=$(QT_QPA_PLATFORM=wayland QT_QUICK_BACKEND=software timeout 45 qs --no-color -p "$config/shell.qml" 2>&1) || { echo "$log"; exit 1; }
  grep -E '^ *ERROR|KEEP' <<<"$log" || true
  grep -q "KEEP $scenario passed=[1-9][0-9]* failed=0$" <<<"$log" || { echo "$log"; exit 1; }
  if [[ $scenario == normal ]]; then
    for ((i = 0; i < 100; i++)); do
      jq -e '(.bar.layout.right | length) == 2' "$layout" >/dev/null && break
      sleep 0.1
    done
    jq -e '(.bar.layout.right | map([.id, (.note | length), .n])) == [["example.one",2000000,null],["example.one",0,9]]' "$layout" >/dev/null
  else
    jq -e '.bar.layout.right == []' "$layout" >/dev/null
  fi
  if [[ $scenario == normal || $scenario == builtin ]]; then
    mapfile -d '' -t files < <(find "$dir" -name 'entry-*.json' -size +0c -print0)
    [[ ${#files[@]} == 1 && $(stat -c %a "$dir") == 700 && $(stat -c %a "${files[0]}") == 600 ]]
    jq -e '.labels["example.one"] == "CANARY-7f3a9c" and .extra == [true,"keep"]' "${files[0]}" >/dev/null
  fi
  if grep -q 'CANARY-7f3a9c' <<<"$log" || grep -q 'CANARY-7f3a9c' "$HOME/calls" 2>/dev/null; then exit 1; fi
done
