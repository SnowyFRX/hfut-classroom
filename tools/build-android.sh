#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release --split-per-abi --target-platform "${HFUT_ANDROID_PLATFORMS:-android-arm64}" --split-debug-info=build/symbols
printf '\nAPK: %s/build/app/outputs/flutter-apk/\n' "$PWD"
