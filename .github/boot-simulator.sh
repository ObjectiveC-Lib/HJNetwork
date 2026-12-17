#!/bin/bash
# Boots an iPhone simulator with the newest iOS of this Xcode and prints its destination for xcodebuild. In GitHub Actions
# the next steps get it as DESTINATION. No name is fixed here: each image has other devices.
#
# For minutes after the boot the system is so busy that a request can wait longer than the tests do. With the boot
# before the build it has settled when the tests start.
set -euo pipefail

id=$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
found = []
for runtime, items in devices.items():
    version = re.search(r"SimRuntime\.iOS-([0-9-]+)$", runtime)
    if not version: continue
    for item in items:
        if item["name"].startswith("iPhone"):
            found.append(([int(part) for part in version.group(1).split("-")], item["name"], item["udid"]))
if not found: sys.exit("There is no iPhone simulator")
newest = max(found)
print("Simulator: %s, iOS %s" % (newest[1], ".".join(map(str, newest[0]))), file=sys.stderr)
print(newest[2])
')
xcrun simctl bootstatus "$id" -b >&2
destination="platform=iOS Simulator,id=$id"
echo "$destination"
if [ -n "${GITHUB_ENV:-}" ]; then echo "DESTINATION=$destination" >> "$GITHUB_ENV"; fi
