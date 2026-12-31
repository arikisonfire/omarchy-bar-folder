#!/bin/bash
# What the plugins inside the folder can reach of each other (scope.qml), and
# what becomes of a panel that cannot be loaded (panels.qml): runs both against
# the real FolderService.qml and HostedWidget.qml, in a Quickshell config of
# its own that is deleted afterwards. Needs quickshell and Omarchy's shell, but
# no running session.
#
#   OMARCHY_PATH=/usr/share/omarchy bash tests/test-scope.sh

set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
omarchy=${OMARCHY_PATH:-/usr/share/omarchy}
[[ -d $omarchy/shell/Commons ]] || { echo "no Omarchy shell in $omarchy" >&2; exit 1; }
command -v qs >/dev/null || { echo "quickshell (qs) is not installed" >&2; exit 1; }

config=$(mktemp -d)
trap 'rm -rf -- "$config"' EXIT
cp -r -- "$repo"/*.qml "$repo/lib" "$config/"
cp -- "$repo/tests/probe.qml" "$config/"
cp -- "$repo/tests/scope.qml" "$config/shell.qml"
ln -s -- "$omarchy/shell/Commons" "$config/Commons"
ln -s -- "$omarchy/shell/Ui" "$config/Ui"

# Runs shell.qml, which ends with the line "<name> passed=<n> failed=<n>".
run() {
  log=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software timeout 60 qs --no-color -p "$config/shell.qml" 2>&1) || { echo "$1: Quickshell failed" >&2; exit 1; }
  grep -E "^ *ERROR|$1" <<<"$log" || true
  grep -q "$1 passed=[1-9][0-9]* failed=0\$" <<<"$log" || { echo "$1: failed" >&2; exit 1; }
}
run SCOPE

cp -- "$repo/tests/panels.qml" "$config/shell.qml"
SCENARIO=file run "PANELS file"

printf 'import QtQuick\nLoader { noSuchProperty: true }\n' >"$config/PanelLoader.qml"
SCENARIO=loader run "PANELS loader"
# Two panels, one of which came back into the folder and was tried again.
[[ $(grep -c 'Bar Folder: could not make a loader for the panel of example\.' <<<"$log") == 3 ]] || { echo "PANELS loader: wrong warnings" >&2; exit 1; }
