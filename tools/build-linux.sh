#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build linux --release --split-debug-info=build/symbols
dart compile exe bin/hfut.dart -o build/linux/x64/release/bundle/hfut_cli
bash tools/package-linux.sh build/linux/x64/release/bundle "${1:-build/packages}"
