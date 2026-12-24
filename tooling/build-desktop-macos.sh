#!/usr/bin/env bash
# Builds the Mac desktop app into one signed .dmg per chip:
#   tooling/build-desktop-macos.sh [--out dist] [--arch all|arm64|x64] [--entry <dart file>] [--build-name <x.y.z>] [--build-number <code>] [--flutter <bin>] [--dry-run]
#
# One universal Flutter build is thinned per chip and gets that chip's SHA-256-verified Node 22 LTS
# with its npm (Contents/Resources/node). --entry builds another entry point and names artifacts with
# -entry. The version comes from --build-name/--build-number, else app/pubspec.yaml and
# tooling/build_number.py, as in the Linux and Windows scripts.
#
# Signing (docs/release.md):
#   DSH_MAC_IDENTITY        a code signing identity in the keychain; unset signs ad hoc
#   DSH_MAC_NOTARY_PROFILE  with a "Developer ID Application" identity: an `xcrun notarytool
#                           store-credentials` profile; the .dmg is notarized and stapled
set -euo pipefail

# https://nodejs.org/dist/v22.24.0/SHASUMS256.txt
readonly NODE_VERSION="22.24.0"
readonly NODE_SHA256_arm64="3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b"
readonly NODE_SHA256_x64="c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/app"
BUILT="$APP/build/macos/Build/Products/Release/DSH Go.app"

usage() { sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { printf 'build-desktop-macos: %s\n' "$*" >&2; exit 1; }

out_dir="$ROOT/dist"
arch="all"
entry=""
build_name=""
build_number=""
flutter_bin="${FLUTTER_BIN:-flutter}"
dry_run=0

while (($#)); do
  option="$1"
  case "$option" in
    --dry-run) dry_run=1; shift; continue ;;
    -h | --help) usage; exit 0 ;;
    --*=*) value="${option#*=}"; option="${option%%=*}"; shift ;;
    --*) (($# >= 2)) || die "$option needs a value"; value="$2"; shift 2 ;;
    *) usage >&2; die "unknown option: $option" ;;
  esac
  case "$option" in
    --out) out_dir="$value" ;;
    --arch) arch="$value" ;;
    --entry) entry="$value" ;;
    --build-name) build_name="$value" ;;
    --build-number) build_number="$value" ;;
    --flutter) flutter_bin="$value" ;;
    *) usage >&2; die "unknown option: $option" ;;
  esac
done

case "$arch" in
  all) chips=(arm64 x64) ;;
  arm64 | x64) chips=("$arch") ;;
  *) die "--arch must be one of: all, arm64, x64 (got $arch)" ;;
esac

pubspec=$(sed -nE 's/^version:[[:space:]]*([^[:space:]]+).*/\1/p' "$APP/pubspec.yaml" | head -1 | tr -d '\r')
version="${build_name:-${pubspec%%+*}}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "build name must be X.Y.Z or X.Y.Z-pre: $version"
if [[ -n "$build_number" ]]; then
  [[ "$build_number" =~ ^[0-9]+$ ]] && ((10#$build_number >= 2 && 10#$build_number <= 2100000000)) \
    || die "build number must be 2..2100000000: $build_number"
  code=$((10#$build_number))
elif [[ "$pubspec" == *+* ]] && ((10#${pubspec#*+} > 1)); then
  code=$((10#${pubspec#*+}))
else
  code=$(python3 "$ROOT/tooling/build_number.py")
fi

build_args=(build macos --release --no-pub --build-name "$version" --build-number "$code"
  "--dart-define=DSH_APP_VERSION=$version+$code")
[[ -z "$entry" ]] || build_args+=(-t "$entry")

if ((dry_run)); then
  printf '%s\n' "$flutter_bin ${build_args[*]}"
  exit 0
fi

[[ "$(uname -s)" == Darwin ]] || die "a Mac with Xcode is required (got $(uname -s))"
xcodebuild -version >/dev/null 2>&1 || die "select a full Xcode first (xcode-select -s /Applications/Xcode.app)"
command -v "$flutter_bin" >/dev/null 2>&1 || die "required tool not found: $flutter_bin"

rm -rf "$BUILT"
(
  cd "$APP"
  "$flutter_bin" pub get --enforce-lockfile
  "$flutter_bin" "${build_args[@]}"
)
[[ -x "$BUILT/Contents/MacOS/DSH Go" ]] || die "Flutter built no app at $BUILT"

cache_dir="$ROOT/tooling/.node-cache"
mkdir -p "$cache_dir" "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"
work_dir=$(mktemp -d "$cache_dir/work.XXXXXX")
mounted=""
cleanup() {
  [[ -z "$mounted" ]] || hdiutil detach "$mounted" -force >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

fetch_node() {
  local archive="$1" expected="$2" file="$cache_dir/$1"
  if [[ ! -f "$file" ]]; then
    curl -fsSL --retry 3 --output "$work_dir/$archive" "https://nodejs.org/dist/v${NODE_VERSION}/$archive"
    mv "$work_dir/$archive" "$file"
  fi
  if [[ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$expected" ]]; then
    rm -f "$file"
    die "$archive is not the pinned $expected"
  fi
}

identity="${DSH_MAC_IDENTITY:--}"
sign_args=(--force --sign "$identity")
# The hardened runtime is what notarization asks for; without a team it would refuse our own frameworks.
if [[ "$identity" == "Developer ID Application"* ]]; then
  sign_args+=(--options runtime --timestamp)
fi

sign_app() {
  local app="$1" part
  while IFS= read -r -d '' part; do
    codesign "${sign_args[@]}" "$part"
  done < <(find "$app/Contents/Frameworks" -maxdepth 1 \( -name '*.dylib' -o -name '*.framework' \) -print0)
  codesign "${sign_args[@]}" --entitlements "$ROOT/tooling/desktop/macos/node.entitlements" "$app/Contents/Resources/node/bin/node"
  codesign "${sign_args[@]}" --entitlements "$APP/macos/Runner/Release.entitlements" "$app"
  codesign --verify --strict --deep "$app"
}

# The window Finder opens for the disk image: the app, and where to drag it. Only looks: a build
# without a screen goes on.
arrange() {
  perl -e 'alarm 60; exec @ARGV' osascript - "$1" <<'APPLESCRIPT' >/dev/null 2>&1 || echo "build-desktop-macos: the disk image keeps Finder's own layout" >&2
on run argv
  tell application "Finder"
    tell disk (item 1 of argv)
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {240, 180, 780, 520}
      set theOptions to the icon view options of container window
      set arrangement of theOptions to not arranged
      set icon size of theOptions to 112
      set position of item "DSH Go.app" of container window to {150, 150}
      set position of item "Applications" of container window to {390, 150}
      update without registering applications
      delay 1
      close
    end tell
  end tell
end run
APPLESCRIPT
}

suffix=""
[[ -z "$entry" ]] || suffix="-entry"
for chip in "${chips[@]}"; do
  slice=arm64; pinned="$NODE_SHA256_arm64"
  if [[ "$chip" == x64 ]]; then slice=x86_64; pinned="$NODE_SHA256_x64"; fi
  node="node-v${NODE_VERSION}-darwin-$chip"
  fetch_node "$node.tar.gz" "$pinned"

  stage="$work_dir/$chip"
  app="$stage/DSH Go.app"
  mkdir -p "$stage"
  ditto --arch "$slice" "$BUILT" "$app"
  mkdir -p "$app/Contents/Resources/node"
  tar -xzf "$cache_dir/$node.tar.gz" -C "$app/Contents/Resources/node" --strip-components 1 \
    "$node/LICENSE" "$node/bin/node" "$node/lib/node_modules/npm"
  sign_app "$app"
  for binary in "$app/Contents/MacOS/DSH Go" "$app/Contents/Frameworks/App.framework/App" "$app/Contents/Resources/node/bin/node"; do
    [[ "$(lipo -archs "$binary")" == "$slice" ]] || die "$binary is not $slice only"
  done

  dmg="$out_dir/dsh-go-macos-$chip-$version$suffix.dmg"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -volname "DSH Go" -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$work_dir/$chip.dmg"
  mounted=$(hdiutil attach "$work_dir/$chip.dmg" -readwrite -noverify -noautoopen | sed -nE 's#.*(/Volumes/.*)$#\1#p' | tail -1)
  [[ -n "$mounted" ]] || die "the disk image did not mount"
  arrange "$(basename "$mounted")"
  sync
  hdiutil detach "$mounted" -force >/dev/null
  mounted=""
  rm -f "$dmg"
  hdiutil convert -quiet "$work_dir/$chip.dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg"
  if [[ "$identity" != "-" ]]; then codesign "${sign_args[@]}" "$dmg"; fi
  if [[ -n "${DSH_MAC_NOTARY_PROFILE:-}" ]]; then
    [[ "$identity" == "Developer ID Application"* ]] || die "notarizing needs a Developer ID Application identity"
    xcrun notarytool submit "$dmg" --keychain-profile "$DSH_MAC_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
  fi
  hdiutil verify -quiet "$dmg"
  printf '%s  %s\n' "$(shasum -a 256 "$dmg" | cut -d' ' -f1)" "$dmg"
done
