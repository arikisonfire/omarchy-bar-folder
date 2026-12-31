#!/bin/bash
# What the plugins inside the folder can reach of each other: runs scope.qml
# against the real FolderService.qml and HostedWidget.qml, in a Quickshell
# config of its own that is deleted afterwards. Needs quickshell and Omarchy's
# shell, but no running session.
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

log=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software timeout 60 qs --no-color -p "$config/shell.qml" 2>&1) || { echo "scope: Quickshell failed" >&2; exit 1; }
grep -E '^ *ERROR|SCOPE' <<<"$log" || true
grep -q 'SCOPE passed=[1-9][0-9]* failed=0$' <<<"$log" || { echo "scope: failed" >&2; exit 1; }
