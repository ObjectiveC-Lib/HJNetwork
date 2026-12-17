#!/bin/bash
# Fails if a UI test of an example did not run and pass according to the log of xcodebuild. A skipped test, or a file that is
# missing from the target, would otherwise look like a success. Usage: check-ui-tests.sh log file...
set -euo pipefail
log="$1"
shift
missing=0
count=0
for file in "$@"; do
  for name in $(sed -nE 's/^ *(- \(void\)|func )(test[A-Za-z0-9_]*).*$/\2/p' "$file"); do
    count=$((count + 1))
    if ! grep -qE "Test Case '-\[[A-Za-z0-9_.]+ $name\]' passed" "$log"; then
      echo "Not run, skipped or failed: $name in $file"
      missing=1
    fi
  done
done
if [ "$count" -eq 0 ]; then echo "No tests found"; exit 1; fi
[ "$missing" -eq 0 ] || exit 1
echo "All $count UI tests ran and passed"
