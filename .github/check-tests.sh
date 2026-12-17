#!/bin/bash
# Fails if a test class of this repository did not run and pass according to the log of xcodebuild. A test target that is
# missing from the scheme, or that did not start, would otherwise look like a success.
set -euo pipefail
cd "$(dirname "$0")/.."
missing=0
count=0
for file in $(find Tests -name '*Tests.m' | sort); do
  # Not only at the start of a line: the system log can be written into the same one.
  # The classes with tests are named like their files or listed in them, helpers have another suffix
  for class in $(sed -nE 's/^@implementation ([A-Za-z0-9_]+Tests)( .*)?$/\1/p' "$file"); do
    count=$((count + 1))
    if ! grep -qE "Test Case '-\[([A-Za-z0-9_]+\.)?$class [A-Za-z0-9_]+\]' passed" "$1" ||
       ! grep -qE "Test Suite '$class' passed" "$1"; then
      echo "Not run, or failed: $class"
      missing=1
    fi
  done
done
if [ "$count" -eq 0 ]; then echo "No test classes found"; exit 1; fi
[ "$missing" -eq 0 ] || exit 1
echo "All $count test classes ran and passed"
