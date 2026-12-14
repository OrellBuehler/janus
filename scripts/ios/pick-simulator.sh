#!/usr/bin/env bash
# Prints the id of the simulator the tests run on: the newest available
# iPhone Pro (not Pro Max) of the newest iOS runtime, erased.
set -euo pipefail

DEVICE_ID=$(xcrun simctl list devices available --json | jq -r '
  [.devices | to_entries[]
   | select(.key | test("iOS"))
   | .value[]
   | select(.name | test("^iPhone [0-9]+ Pro$"))
   | .udid] | last')
if [ -z "$DEVICE_ID" ] || [ "$DEVICE_ID" = "null" ]; then
  echo "No iPhone Pro simulator available" >&2
  xcrun simctl list devices available >&2
  exit 1
fi
xcrun simctl shutdown "$DEVICE_ID" >/dev/null 2>&1 || true
xcrun simctl erase "$DEVICE_ID"
echo "$DEVICE_ID"
