#!/usr/bin/env bash
# Runs native-test.swift against macos/Runner's sources. Needs a `flutter` whose Mac engine is downloaded.
set -euo pipefail
cd "$(dirname "$0")/../../.."
flutter_root="$(cd "$(dirname "$(readlink -f "$(command -v flutter)")")/.." && pwd)"
framework=$(find "$flutter_root/bin/cache/artifacts/engine/darwin-x64" -maxdepth 4 -name FlutterMacOS.framework -path '*macos*' | head -1)
[[ -n "$framework" ]] || { echo "no FlutterMacOS.framework: run flutter precache --macos" >&2; exit 1; }
frameworks="$(dirname "$framework")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp tooling/desktop/macos/native-test.swift "$work/main.swift"
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
  app/macos/Runner/DesktopFiles.swift app/macos/Runner/DesktopMenu.swift "$work/main.swift" -o "$work/native-test"
"$work/native-test"
