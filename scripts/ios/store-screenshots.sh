#!/usr/bin/env bash
# Captures the App Store screenshots from a booted simulator, in English and German.
# The Debug app is launched once per screen on the synthetic camera with the
# launch arguments of the UI tests, so nothing has to be tapped.
#
# Usage: store-screenshots.sh <simulator udid> <output dir>
set -euo pipefail

DEVICE_ID="$1"
OUT_DIR="$2"
BUNDLE_ID="ch.orellbuehler.janus"
SETTLE_SECONDS="${SETTLE_SECONDS:-8}"

xcrun simctl status_bar "$DEVICE_ID" override \
  --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl ui "$DEVICE_ID" appearance dark

# capture <locale> <name> <launch arguments...>
capture() {
  local locale="$1" name="$2"
  shift 2
  xcrun simctl terminate "$DEVICE_ID" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl launch "$DEVICE_ID" "$BUNDLE_ID" -uitest "$@" \
    -AppleLanguages "($locale)" -AppleLocale "${locale}_CH" >/dev/null
  sleep "$SETTLE_SECONDS"
  mkdir -p "$OUT_DIR/$locale"
  xcrun simctl io "$DEVICE_ID" screenshot "$OUT_DIR/$locale/$name.png"
}

# The first launch after an install measures the formats and is slow: throw it away.
xcrun simctl launch "$DEVICE_ID" "$BUNDLE_ID" -uitest >/dev/null
sleep 20

for locale in en de; do
  capture "$locale" pip -layout pip
  capture "$locale" side-by-side -layout sideBySide
  capture "$locale" top-bottom -layout topBottom
  capture "$locale" settings -screen settings
done

xcrun simctl ui "$DEVICE_ID" appearance light
xcrun simctl status_bar "$DEVICE_ID" clear
