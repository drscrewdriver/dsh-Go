#!/usr/bin/env bash
# Builds integration_test/macos_probe.dart, runs it as an installed app and lets it update itself to
# a built .dmg. For a throwaway Mac, as smoke.sh.
#   tooling/desktop/macos/probe.sh <dmg> <folder for probe.json and the picture>
set -euo pipefail
dmg="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
cd "$(dirname "$0")/../../../app"
flutter build macos --debug --no-pub -t integration_test/macos_probe.dart
app="$HOME/Applications/DSH Go.app"
mkdir -p "$HOME/Applications"
[[ ! -e "$app" ]] || { echo "$app is already there" >&2; exit 1; }
ditto "build/macos/Build/Products/Debug/DSH Go.app" "$app"
DSH_PROBE_OUT="$out" DSH_PROBE_DMG="$dmg" "$app/Contents/MacOS/DSH Go" >"$out/probe.log" 2>&1 &
for ((i = 0; i < 600; i++)); do [[ -e "$out/webview" || -s "$out/probe.json" ]] && break; sleep 0.2; done
screencapture -x "$out/webview.png"
for ((i = 0; i < 900; i++)); do [[ -s "$out/probe.json" ]] && break; sleep 0.2; done
cat "$out/probe.json" || { tail -40 "$out/probe.log"; exit 1; }
echo
# The app is now the one from the disk image, and it opened by itself.
for ((i = 0; i < 150; i++)); do pgrep -fq "$app/Contents/MacOS/DSH Go" && [[ -x "$app/Contents/Resources/node/bin/node" ]] && break; sleep 0.2; done
sleep 3
codesign --verify --strict --deep "$app"
pgrep -fl "$app/Contents/MacOS/DSH Go"
osascript -e 'tell application "System Events" to count windows of process "DSH Go"'
python3 - "$out/probe.json" "$app" <<'PY'
import json, os, sys
found, app = json.load(open(sys.argv[1])), sys.argv[2]
want = {"keychain": True, "webView": [True, "true"], "loginItem": [True, True, True], "dmg": True, "update": ["success", None]}
wrong = {k: found.get(k) for k, v in want.items() if found.get(k) != v}
if not os.path.exists(app + "/Contents/Resources/node/bin/node"):
    wrong["replaced"] = False
sys.exit(f"::error::{wrong}" if wrong else 0)
PY
osascript -e 'tell application "DSH Go" to quit' >/dev/null 2>&1 || true
