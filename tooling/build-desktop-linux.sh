#!/usr/bin/env bash
# Builds the Linux x64 desktop app into a single-file AppImage and/or portable tar.gz bundle:
#   tooling/build-desktop-linux.sh [--out dist] [--format all|appimage|tar] [--entry <dart file>] [--build-name <x.y.z>] [--build-number <code>] [--flutter <bin>] [--dry-run]
#
# --entry builds another entry point and names artifacts with -entry; the shipped build omits --entry.
# Each build passes --build-name, --build-number, and --dart-define=DSH_APP_VERSION=<name>+<code>
# (UTC+8 build minute from tooling/build_number.py unless --build-number or a non-placeholder pubspec +N
# is set) so AppInfo.version matches the build and LocalHost upgrades ~/.dsh-go/host automatically.
# Packages the release bundle plus SHA-256-verified Node 22 LTS (data/node/node), non-default GTK
# desktop plugin libs (libayatana-appindicator3 / libdbusmenu / libsecret) with $ORIGIN RPATH,
# and either a Type 2 FUSE3 AppImage (default) or portable tar.gz with Freedesktop launcher files.
set -euo pipefail

# https://nodejs.org/dist/v22.24.0/SHASUMS256.txt
readonly NODE_VERSION="22.24.0"
readonly NODE_ARCHIVE="node-v${NODE_VERSION}-linux-x64.tar.xz"
readonly NODE_URL="https://nodejs.org/dist/v${NODE_VERSION}/${NODE_ARCHIVE}"
readonly NODE_SHA256="d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2"

# https://github.com/AppImage/type2-runtime/releases/tag/20251108
readonly APPIMAGE_RUNTIME_VERSION="20251108"
readonly APPIMAGE_RUNTIME_FILE="runtime-x86_64-${APPIMAGE_RUNTIME_VERSION}"
readonly APPIMAGE_RUNTIME_URL="https://github.com/AppImage/type2-runtime/releases/download/${APPIMAGE_RUNTIME_VERSION}/runtime-x86_64"
readonly APPIMAGE_RUNTIME_SHA256="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"

readonly APP_ID="io.github.ccch1mneyyy.dsh_go"

# Optional desktop runtime libraries not pre-installed on stock Ubuntu/Fedora/Arch desktops.
# Core platform libraries (glibc, GTK3, GLib, X11, EGL/GL, PulseAudio/PipeWire) stay on the host.
readonly BUNDLED_SYSTEM_LIBS=(
  "libayatana-appindicator3.so.1"
  "libayatana-indicator3.so.7"
  "libayatana-ido3-0.4.so.0"
  "libdbusmenu-glib.so.4"
  "libdbusmenu-gtk3.so.4"
  "libsecret-1.so.0"
)

ROOT=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APP="$ROOT/app"
RELEASE_DIR="$APP/build/linux/x64/release/bundle"

usage() { sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { printf 'build-desktop-linux: %s\n' "$*" >&2; exit 1; }

out_dir="$ROOT/dist"
format="all"
entry=""
build_name=""
build_number=""
flutter_bin="${FLUTTER_BIN:-flutter}"
dry_run=0

while (($#)); do
  case "$1" in
    --out)
      (($# >= 2)) || die "--out needs a value"
      out_dir="$2"; shift 2 ;;
    --out=*)
      out_dir="${1#*=}"; shift ;;
    --format)
      (($# >= 2)) || die "--format needs a value"
      format="$2"; shift 2 ;;
    --format=*)
      format="${1#*=}"; shift ;;
    --entry)
      (($# >= 2)) || die "--entry needs a value"
      entry="$2"; shift 2 ;;
    --entry=*)
      entry="${1#*=}"; shift ;;
    --build-name)
      (($# >= 2)) || die "--build-name needs a value"
      build_name="$2"; shift 2 ;;
    --build-name=*)
      build_name="${1#*=}"; shift ;;
    --build-number)
      (($# >= 2)) || die "--build-number needs a value"
      build_number="$2"; shift 2 ;;
    --build-number=*)
      build_number="${1#*=}"; shift ;;
    --flutter)
      (($# >= 2)) || die "--flutter needs a value"
      flutter_bin="$2"; shift 2 ;;
    --flutter=*)
      flutter_bin="${1#*=}"; shift ;;
    --dry-run)
      dry_run=1; shift ;;
    -h | --help)
      usage; exit 0 ;;
    *)
      usage >&2; die "unknown option: $1" ;;
  esac
done

case "$format" in
  all | appimage | tar) ;;
  *) die "--format must be one of: all, appimage, tar (got $format)" ;;
esac

want_tar=0
want_appimage=0
[[ "$format" == "all" || "$format" == "tar" ]] && want_tar=1
[[ "$format" == "all" || "$format" == "appimage" ]] && want_appimage=1

pubspec_line=$(grep -m1 -E '^version:[[:space:]]*[^[:space:]+]+(\+[0-9]+)?' "$APP/pubspec.yaml" | tr -d '\r' || true)
[[ -n "$pubspec_line" ]] || die "version not found in app/pubspec.yaml"
pubspec_raw=$(printf '%s\n' "$pubspec_line" | sed -E 's/^version:[[:space:]]*([^[:space:]]+).*/\1/')
pubspec_name="${pubspec_raw%%+*}"
pubspec_build=""
if [[ "$pubspec_raw" == *+* ]]; then
  pubspec_build="${pubspec_raw#*+}"
fi

version="${build_name:-$pubspec_name}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
  || die "build name must be X.Y.Z or X.Y.Z-pre: $version"

if [[ -n "$build_number" ]]; then
  [[ "$build_number" =~ ^[0-9]+$ ]] || die "build number is a positive integer: $build_number"
  code=$((10#$build_number))
  ((code != 1)) || die "build number 1 is reserved for the pubspec placeholder; omit --build-number for automatic numbering"
  ((code >= 1 && code <= 2100000000)) || die "build number must be 2..2100000000: $build_number"
elif [[ -n "$pubspec_build" && "$pubspec_build" =~ ^[0-9]+$ ]] && ((10#$pubspec_build > 1)); then
  code=$((10#$pubspec_build))
  ((code <= 2100000000)) || die "pubspec build number exceeds 2100000000: $code"
else
  if command -v python3 >/dev/null 2>&1; then
    code=$(python3 "$ROOT/tooling/build_number.py")
  elif command -v python >/dev/null 2>&1; then
    code=$(python "$ROOT/tooling/build_number.py")
  else
    die "python3 is required to compute the build number (tooling/build_number.py)"
  fi
fi

app_version="${version}+${code}"
build_args=(
  build linux --release --no-pub
  --build-name "$version"
  --build-number "$code"
  "--dart-define=DSH_APP_VERSION=$app_version"
)
if [[ -n "$entry" ]]; then
  build_args+=(-t "$entry")
fi

if ((dry_run)); then
  printf '%s\n' "$flutter_bin ${build_args[*]}"
  exit 0
fi

host_os=$(uname -s)
host_arch=$(uname -m)
[[ "$host_os" == Linux && "$host_arch" == x86_64 ]] \
  || die "Linux x86_64 host required (got ${host_os}/${host_arch})"

required_tools=("$flutter_bin" curl tar sha256sum patchelf ldd)
if ((want_appimage)); then
  required_tools+=(mksquashfs)
fi
for tool in "${required_tools[@]}"; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

# Clean previous Release output so stale binaries, assets or cross-entry leftovers never leak into the bundle.
rm -rf "$RELEASE_DIR"

(
  cd "$APP"
  "$flutter_bin" pub get
  "$flutter_bin" "${build_args[@]}"
)

cache_dir="$ROOT/tooling/.node-cache"
mkdir -p "$cache_dir"

work_dir=""
download_tmp=""
cleanup() {
  if [[ -n "$download_tmp" ]]; then
    rm -f "$download_tmp"
  fi
  if [[ -n "$work_dir" ]]; then
    rm -rf "$work_dir"
  fi
}
trap cleanup EXIT

fetch_verified() {
  local url="$1" dest="$2" expected_sha="$3" label="$4"
  if [[ ! -f "$dest" ]]; then
    download_tmp=$(mktemp "$cache_dir/.$(basename "$dest").tmp.XXXXXX")
    curl -fsSL --retry 3 --output "$download_tmp" "$url"
    mv -f "$download_tmp" "$dest"
    download_tmp=""
  fi
  local actual_sha
  actual_sha=$(sha256sum "$dest" | awk '{print tolower($1)}')
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    rm -f "$dest"
    die "$label hash $actual_sha is not the pinned $expected_sha"
  fi
}

node_tarball="$cache_dir/$NODE_ARCHIVE"
fetch_verified "$NODE_URL" "$node_tarball" "$NODE_SHA256" "Node tarball"

runtime_bin=""
if ((want_appimage)); then
  runtime_bin="$cache_dir/$APPIMAGE_RUNTIME_FILE"
  fetch_verified "$APPIMAGE_RUNTIME_URL" "$runtime_bin" "$APPIMAGE_RUNTIME_SHA256" "AppImage runtime"
fi

entry_suffix=""
if [[ -n "$entry" ]]; then
  entry_suffix="-entry"
fi
bundle_name="dsh-go-linux-x64-${version}${entry_suffix}"

work_dir=$(mktemp -d "$cache_dir/work.XXXXXX")
extract_dir="$work_dir/extract"
stage_dir="$work_dir/$bundle_name"
mkdir -p "$extract_dir" "$stage_dir"

cp -a "$RELEASE_DIR/." "$stage_dir/"

tar -xJf "$node_tarball" -C "$extract_dir" "node-v${NODE_VERSION}-linux-x64/bin/node"
install -Dm755 "$extract_dir/node-v${NODE_VERSION}-linux-x64/bin/node" "$stage_dir/data/node/node"
printf '%s\n' "$NODE_VERSION" > "$stage_dir/data/node/VERSION"

resolve_system_lib() {
  local soname="$1"
  local path=""
  for so in "$stage_dir/lib"/*_plugin.so; do
    [[ -f "$so" ]] || continue
    path=$(ldd "$so" 2>/dev/null | awk -v s="$soname" '$1 == s && $3 ~ /^\// { print $3; exit }' || true)
    [[ -n "$path" ]] && break
  done
  if [[ -z "$path" ]] && command -v ldconfig >/dev/null 2>&1; then
    path=$(ldconfig -p | awk -v s="$soname" '$1 == s { print $NF; exit }' || true)
  fi
  [[ -n "$path" && -f "$path" ]] || die "required runtime library not found on build host: $soname"
  readlink -f "$path"
}

for soname in "${BUNDLED_SYSTEM_LIBS[@]}"; do
  src_lib=$(resolve_system_lib "$soname")
  install -Dm644 "$src_lib" "$stage_dir/lib/$soname"
done

# Point plugin and bundled system .so libraries at $ORIGIN so they resolve siblings
# without build-host RUNPATH leaks or LD_LIBRARY_PATH pollution of child CLIs.
# Never run patchelf on libapp.so (Flutter AOT snapshot).
for so in "$stage_dir/lib"/*_plugin.so; do
  [[ -f "$so" ]] || continue
  patchelf --set-rpath '$ORIGIN' "$so"
done
for soname in "${BUNDLED_SYSTEM_LIBS[@]}"; do
  patchelf --set-rpath '$ORIGIN' "$stage_dir/lib/$soname"
done

install -Dm644 "$ROOT/tooling/desktop/dsh-go.desktop" "$stage_dir/dsh-go.desktop"
install -Dm755 "$ROOT/tooling/desktop/install-linux.sh" "$stage_dir/install-linux.sh"

forbidden=(
  "native_assets.json"
  "lib/native_assets.json"
  "data/flutter_assets/native_assets.json"
  "data/flutter_assets/kernel_blob.bin"
  "data/flutter_assets/isolate_snapshot_data"
  "data/flutter_assets/vm_snapshot_data"
)
for rel in "${forbidden[@]}"; do
  if [[ -e "$stage_dir/$rel" ]]; then
    die "unexpected non-release file in staged bundle: $rel"
  fi
done

required_files=(
  "dsh_go"
  "lib/libapp.so"
  "lib/libflutter_linux_gtk.so"
  "lib/libsqlite3.so"
  "lib/libwebrtc.so"
  "lib/libsherpa-onnx-c-api.so"
  "lib/libonnxruntime.so"
  "data/icudtl.dat"
  "data/node/node"
  "data/node/VERSION"
  "data/flutter_assets/NativeAssetsManifest.json"
  "data/flutter_assets/desktop/app_icon.png"
  "dsh-go.desktop"
  "install-linux.sh"
)
for soname in "${BUNDLED_SYSTEM_LIBS[@]}"; do
  required_files+=("lib/$soname")
done
for rel in "${required_files[@]}"; do
  if [[ ! -f "$stage_dir/$rel" ]]; then
    die "missing required file in staged bundle: $rel"
  fi
done

required_execs=(
  "dsh_go"
  "data/node/node"
  "install-linux.sh"
)
for rel in "${required_execs[@]}"; do
  if [[ ! -x "$stage_dir/$rel" ]]; then
    die "required executable is not marked executable in staged bundle: $rel"
  fi
done

grep -Fq 'libsqlite3.so' "$stage_dir/data/flutter_assets/NativeAssetsManifest.json" \
  || die "data/flutter_assets/NativeAssetsManifest.json does not reference libsqlite3.so"

# Verify dynamic resolution of dsh_go and bundled shared libraries (skip libapp.so AOT
# snapshot and libdartjni.so which only links JVM on Android/JVM platforms).
check_ldd_target() {
  local target="$1"
  local missing
  missing=$(ldd "$target" 2>&1 | grep 'not found' || true)
  if [[ -n "$missing" ]]; then
    die "unresolved shared libraries in $(basename "$target"): $missing"
  fi
}
check_ldd_target "$stage_dir/dsh_go"
for so in "$stage_dir/lib"/*.so*; do
  [[ -f "$so" ]] || continue
  base=$(basename "$so")
  case "$base" in
    libapp.so | libdartjni.so) continue ;;
  esac
  check_ldd_target "$so"
done

mkdir -p "$out_dir"
out_abs=$(CDPATH= cd "$out_dir" && pwd)

printf 'version %s\n' "$app_version"

if ((want_tar)); then
  tar_target="$out_abs/${bundle_name}.tar.gz"
  rm -f "$tar_target"
  tar -czf "$tar_target" -C "$work_dir" "$bundle_name"
  printf 'built %s\n' "$tar_target"
fi

if ((want_appimage)); then
  appdir="$work_dir/AppDir"
  mkdir -p "$appdir/usr/bin" "$appdir/usr/share/applications" "$appdir/usr/share/icons/hicolor/256x256/apps"
  install -Dm755 "$ROOT/tooling/desktop/AppRun" "$appdir/AppRun"
  cp -a "$stage_dir/dsh_go" "$stage_dir/lib" "$stage_dir/data" "$appdir/usr/bin/"

  icon_src="$stage_dir/data/flutter_assets/desktop/app_icon.png"
  install -Dm644 "$icon_src" "$appdir/${APP_ID}.png"
  install -Dm644 "$icon_src" "$appdir/usr/share/icons/hicolor/256x256/apps/${APP_ID}.png"
  ln -sf "${APP_ID}.png" "$appdir/.DirIcon"

  app_desktop="$appdir/${APP_ID}.desktop"
  sed -E "s|^Icon=.*|Icon=${APP_ID}|" "$ROOT/tooling/desktop/dsh-go.desktop" > "$app_desktop"
  chmod 0644 "$app_desktop"
  install -Dm644 "$app_desktop" "$appdir/usr/share/applications/${APP_ID}.desktop"
  if command -v desktop-file-validate >/dev/null 2>&1; then
    desktop-file-validate "$app_desktop"
  fi

  sqfs_img="$work_dir/${bundle_name}.sqfs"
  mksquashfs "$appdir" "$sqfs_img" -root-owned -noappend -comp zstd -Xcompression-level 15 -b 1M -no-progress >/dev/null

  appimage_target="$out_abs/${bundle_name}.AppImage"
  rm -f "$appimage_target"
  cat "$runtime_bin" "$sqfs_img" > "$appimage_target"
  chmod 0755 "$appimage_target"

  expected_offset=$(stat -c %s "$runtime_bin")
  actual_offset=$("$appimage_target" --appimage-offset)
  [[ "$actual_offset" == "$expected_offset" ]] \
    || die "AppImage offset mismatch: got '$actual_offset', expected '$expected_offset'"

  printf 'built %s\n' "$appimage_target"
fi
