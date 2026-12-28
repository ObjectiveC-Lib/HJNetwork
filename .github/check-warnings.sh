#!/bin/bash
# Fails if the log of xcodebuild has compiler warnings from this repository. Those of the dependencies do not count, and
# neither do messages at runtime ("warning: -[Test case] : ..."): some tests cause them on purpose.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ ! -s "$1" ]; then echo "No log: $1"; exit 1; fi # grep would find no warnings in it
if grep -F "$PWD/" "$1" | grep "warning: " | grep -v "/Pods/\|warning: -\[" | sort -u; then
  echo "Warnings found"
  exit 1
fi
echo "No warnings"
