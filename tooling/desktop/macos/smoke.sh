#!/usr/bin/env bash
# Installs a built .dmg on this Mac and walks through what only a real one shows: the host starting
# from the app's own Node, the window's buttons, closing, coming back, full screen, quitting.
#   tooling/desktop/macos/smoke.sh <dmg> <folder for the pictures> [brief]
# brief: only that it opens, starts its host and quits (the Intel one, under Rosetta).
# For a throwaway Mac (CI): it replaces /Applications/DSH Go.app and this account's DSH Go settings,
# and moves the pointer. The terminal needs Accessibility and Screen Recording.
set -euo pipefail
dmg="$1"
shots="$2"
here="$(cd "$(dirname "$0")" && pwd)"
app="/Applications/DSH Go.app"
id=io.github.ccch1mneyyy.dshgo.desktop
host="$HOME/.dsh-go/agents/host.json"
mkdir -p "$shots"

step() { printf '\n== %s\n' "$*"; }
# One failure does not hide the ones after it.
failures=0
fail() {
  failures=$((failures + 1))
  screencapture -x "$shots/failed-$failures.png" || true
  echo "::error::$*"
}
# until <seconds> <what> <command...>
until_true() {
  local seconds="$1" what="$2" i; shift 2
  for ((i = 0; i < seconds * 5; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done
  fail "$what"
}
running() { pgrep -xq "DSH Go"; }
stopped() { ! running; }
ui() { osascript -e "tell application \"System Events\" to tell process \"DSH Go\" to $1" 2>&1 || true; }
# Flutter puts the quit off until Dart is done with it, which AppleScript reports as "User canceled".
quit() { osascript -e 'tell application "DSH Go" to quit' >/dev/null 2>&1 || true; }
windows() { [[ "$(ui 'count windows')" == "$1" ]]; }
frame() { ui 'get {position, size} of window 1' | tr -d ' '; }
shot() { sleep "${2:-2}"; screencapture -x "$shots/$1.png"; }
swiftc -O "$here/pointer.swift" -o "$shots/pointer"
trap 'rm -f "$shots/pointer"' EXIT
pointer() { "$shots/pointer" "$@"; sleep 1; }

step "install"
volume=$(hdiutil attach "$dmg" -nobrowse -noautoopen | sed -nE 's#.*(/Volumes/.*)$#\1#p' | tail -1)
[[ -L "$volume/Applications" ]] || fail "the disk image has no way to Applications"
rm -rf "$app"
ditto "$volume/DSH Go.app" "$app"
hdiutil detach "$volume" >/dev/null
codesign --verify --strict --deep "$app"
"$app/Contents/Resources/node/bin/node" "$app/Contents/Resources/node/lib/node_modules/npm/bin/npm-cli.js" --version

step "first run"
defaults delete "$id" >/dev/null 2>&1 || true
open -a "$app"
until_true 60 "the window did not open" windows 1
until_true 90 "the host did not start" test -s "$host"
program=$(plutil -extract program raw -o - "$host" 2>/dev/null || true)
[[ "$program" == "$app/Contents/Resources/node/bin/node" ]] || fail "the host runs from: $program"
shot first-run 6
ui 'get name of menu bar items of menu bar 1'

step "quit from the app menu"
quit
until_true 15 "it did not quit" stopped
[[ ! -s "$host" ]] || ! pgrep -fq "Resources/node/bin/node" || fail "the host stayed behind"

finish() {
  ((failures == 0)) || { echo "$failures failed"; exit 1; }
  echo "all good"
  exit 0
}
[[ "${3:-}" != brief ]] || finish

step "the desktop"
defaults write "$id" "flutter.desktop_first_run_done" -bool true
open -a "$app"
until_true 60 "the window did not open again" windows 1
shot notice 4
shot light 6
buttons=$(ui 'get position of buttons of window 1' | tr -d ' ')
echo "window $(frame), buttons $buttons"

IFS=, read -r x y w h <<<"$(frame)"
step "the title bar moves the window"
pointer drag $((x + 300)) $((y + 20)) $((x + 360)) $((y + 60))
moved=$(frame); echo "$x,$y,$w,$h -> $moved"
IFS=, read -r x2 y2 w2 h2 <<<"$moved"
# The drag starts once the pointer has gone a few points.
((x2 - x >= 50 && x2 - x <= 70 && y2 - y >= 30 && y2 - y <= 50 && w2 == w && h2 == h)) || fail "dragging the title bar did not move the window"
step "a double-click on it zooms once, another brings it back"
ui 'set size of window 1 to {900, 610}' >/dev/null
ui 'set position of window 1 to {70, 60}' >/dev/null
sleep 1
small=$(frame)
IFS=, read -r x y w h <<<"$small"
pointer double $((x + 200)) $((y + 20))
zoomed=$(frame)
IFS=, read -r x y w h <<<"$zoomed"
pointer double $((x + 200)) $((y + 20))
echo "$small -> $zoomed -> $(frame)"
[[ "$zoomed" != "$small" ]] || fail "a double-click changed nothing (or twice)"
[[ "$(frame)" == "$small" ]] || fail "a second double-click did not bring it back"
IFS=, read -r x y w h <<<"$(frame)"
step "a click beside the buttons folds the sidebar"
pointer click $((x + 90)) $((y + 20))
shot folded 1
pointer click $((x + 90)) $((y + 20))

step "menus reach the app"
ui 'click menu item 1 of menu 1 of menu bar item 7 of menu bar 1' >/dev/null || true
shot shortcuts 1
osascript -e 'tell application "System Events" to key code 53'
osascript -e 'tell application "System Events" to keystroke "3" using command down'
shot devices 2
osascript -e 'tell application "System Events" to keystroke "2" using command down'
shot hive 2
osascript -e 'tell application "System Events" to keystroke "," using command down'
shot settings 2

step "closing hides, opening again shows"
ui 'click button 1 of window 1' >/dev/null
until_true 10 "closing left the window" windows 0
running || fail "closing the window quit the app"
open -a "$app"
until_true 10 "the window did not come back" windows 1

step "full screen, and closing from it"
ui 'set value of attribute "AXFullScreen" of window 1 to true'
shot full-screen 4
osascript -e 'tell application "System Events" to keystroke "w" using command down'
until_true 15 "closing from full screen left the window" windows 0
open -a "$app"
until_true 10 "the window did not come back from full screen" windows 1
[[ "$(ui 'get value of attribute "AXFullScreen" of window 1')" == false ]] || fail "it came back in full screen"

step "dark"
defaults write "$id" "flutter.theme_mode" -string dark
osascript -e 'tell application "System Events" to keystroke "q" using command down'
until_true 15 "⌘Q did not quit" stopped
open -a "$app"
until_true 60 "the window did not open in the dark" windows 1
shot dark 6

step "leave"
quit
until_true 15 "it did not quit at the end" stopped
finish
