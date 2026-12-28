#!/bin/bash
# Runs xcodebuild with its log in <folder>/build.log and its results in <folder>/result.xcresult. Only after the known crash of
# the runtime of Thread Sanitizer, see check-tsan-crash.sh, all tests run again, at most twice. The files of the earlier runs are
# kept as build-1.log, result-1.xcresult and so on: the next checks have to read them too.
# Usage: run-tests.sh folder xcodebuild test...
set -euo pipefail
folder="$1"
shift
for run in 1 2 3; do
  status=0
  "$@" -resultBundlePath "$folder/result.xcresult" 2>&1 | tee "$folder/build.log" || status=$?
  if [ "$status" -eq 0 ]; then exit 0; fi
  "$(dirname "$0")/check-tsan-crash.sh" "$folder/build.log" || exit "$status"
  if [ "$run" -eq 3 ]; then break; fi
  echo "::warning::Thread Sanitizer itself crashed in run $run, all tests run again"
  mv "$folder/build.log" "$folder/build-$run.log"
  if [ -e "$folder/result.xcresult" ]; then mv "$folder/result.xcresult" "$folder/result-$run.xcresult"; fi
done
echo "Thread Sanitizer itself crashed in all $run runs"
exit "$status"
