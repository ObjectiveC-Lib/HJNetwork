#!/bin/bash
# Boots the simulator of a destination, "platform=iOS Simulator,name=…,OS=…".
#
# For minutes after the boot the system is so busy that a request can wait longer than the tests do. With the boot
# before the build it has settled when the tests start.
set -eo pipefail

name=$(sed -E 's/.*name=([^,]+).*/\1/' <<< "$1")
os=$(sed -E 's/.*OS=([^,]+).*/\1/' <<< "$1")
id=$(xcrun simctl list devices "iOS $os" | grep -F "    $name (" | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1) || true
if [ -z "$id" ]; then
    echo "There is no simulator for $1" >&2
    exit 1
fi
xcrun simctl bootstatus "$id" -b
