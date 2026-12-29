#!/usr/bin/env bash
# Builds the web app on Vercel, which has no Flutter preinstalled.
set -euo pipefail

FLUTTER_VERSION="${FLUTTER_VERSION:-3.29.2}"
if ! command -v flutter >/dev/null; then
  git clone --quiet --depth 1 -b "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$HOME/flutter"
  export PATH="$HOME/flutter/bin:$PATH"
fi

cd "$(dirname "$0")/flutter_app"
flutter pub get
flutter build web --release --no-web-resources-cdn
