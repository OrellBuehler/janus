#!/usr/bin/env bash
# Reads changed paths, NUL-terminated (`git diff --name-only --no-renames -z`), and
# prints whether the macOS job of ios.yml has to run: `false` only when none of them
# can change what it builds or tests. Whatever is not listed here can.
set -euo pipefail

empty=true
mac=false
while IFS= read -r -d '' path || [ -n "$path" ]; do
    empty=false
    case $path in
        docs/* | brand/* | store/*) ;;
        */*) mac=true ;;
        *.md) ;;
        *) mac=true ;;
    esac
done
# An empty list says nothing about the change.
if $empty; then
    mac=true
fi
echo "$mac"
