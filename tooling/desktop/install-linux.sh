#!/usr/bin/env bash
# Installs or removes the Freedesktop desktop launcher and icon for an unpacked
# DSH Go Linux bundle.
#
#   ./install-linux.sh
#   ./install-linux.sh --uninstall
set -euo pipefail

APP_ID="io.github.ccch1mneyyy.dsh_go"

usage() { sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { printf 'install-linux: %s\n' "$*" >&2; exit 1; }

uninstall=0
while (($#)); do
  case "$1" in
    --uninstall) uninstall=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

DATA_HOME="${XDG_DATA_HOME:-${HOME:?HOME is not set}/.local/share}"
DATA_HOME="${DATA_HOME%/}"
APPS_DIR="$DATA_HOME/applications"
ICONS_DIR="$DATA_HOME/icons/hicolor/256x256/apps"
DESKTOP_DEST="$APPS_DIR/${APP_ID}.desktop"
ICON_DEST="$ICONS_DIR/${APP_ID}.png"

refresh_desktop_caches() {
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1 && [[ -f "$DATA_HOME/icons/hicolor/index.theme" ]]; then
    gtk-update-icon-cache -q -t "$DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true
  fi
}

if ((uninstall)); then
  rm -f "$DESKTOP_DEST" "$ICON_DEST"
  refresh_desktop_caches
  printf 'removed %s\n' "$DESKTOP_DEST"
  printf 'removed %s\n' "$ICON_DEST"
  exit 0
fi

BUNDLE_DIR=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
[[ "$BUNDLE_DIR" != *$'\n'* && "$BUNDLE_DIR" != *$'\r'* ]] || die "bundle path cannot contain newlines"

BIN_PATH="$BUNDLE_DIR/dsh_go"
ICON_SRC="$BUNDLE_DIR/data/flutter_assets/desktop/app_icon.png"
DESKTOP_SRC="$BUNDLE_DIR/dsh-go.desktop"

[[ -x "$BIN_PATH" ]] || die "missing executable: $BIN_PATH"
[[ -f "$ICON_SRC" ]] || die "missing icon: $ICON_SRC"
[[ -f "$DESKTOP_SRC" ]] || die "missing desktop template: $DESKTOP_SRC"

# Freedesktop Desktop Entry Exec double-quoted argument escaping:
# string-level unescaping precedes Exec argument unquoting and % field expansion.
escape_desktop_exec_arg() {
  local raw="$1" out='"' i ch
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:i:1}"
    case "$ch" in
      '\') out+='\\\\' ;;
      '"') out+='\\"' ;;
      '$') out+='\\$' ;;
      '`') out+='\\`' ;;
      '%') out+='%%' ;;
      *) out+="$ch" ;;
    esac
  done
  out+='"'
  printf '%s' "$out"
}

exec_val=$(escape_desktop_exec_arg "$BIN_PATH")

mkdir -p "$APPS_DIR" "$ICONS_DIR"
install -Dm644 "$ICON_SRC" "$ICON_DEST"
{
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    case "$line" in
      Exec=*) printf 'Exec=%s\n' "$exec_val" ;;
      Icon=*) printf 'Icon=%s\n' "$ICON_DEST" ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < "$DESKTOP_SRC"
} > "$DESKTOP_DEST"
chmod 0644 "$DESKTOP_DEST"

refresh_desktop_caches
printf 'installed %s\n' "$DESKTOP_DEST"
printf 'installed %s\n' "$ICON_DEST"
