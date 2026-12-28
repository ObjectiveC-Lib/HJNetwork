#!/bin/bash
# Succeeds only if a failed run of the tests with Thread Sanitizer failed for nothing but a known crash of its runtime, so that
# the tests can run again. Anything else that failed, or that is not clear, is a failure. Usage: check-tsan-crash.sh log file
#
# While the runtime releases the metadata of a range above 128 KiB (MetaMap::ResetRange), that memory is unmapped for a moment.
# An allocation of another thread at that moment crashes in MetaMap::AllocBlock. The code under test can not avoid it.
set -euo pipefail

python3 -I - "$1" <<'PYTHON'
import re, sys

with open(sys.argv[1], encoding="utf-8", errors="replace") as file:
    lines = file.read().splitlines()

def refuse(reason):
    print("Not only the known crash of Thread Sanitizer: " + reason)
    sys.exit(1)

# Not only at the start of a line: other output can be written into the same one
running = None      # the test that runs
crashed = set()     # the tests that ended with the known crash
crashes = restarts = 0
ended = False
failing = None      # the list at the end of the log
for number, line in enumerate(lines):
    if "WARNING: ThreadSanitizer" in line:
        refuse("data race or another report, line %d" % (number + 1))
    if re.search(r"error: [-+]\[|: error: |xcodebuild: error:|Test Case '.*' failed \(", line):
        refuse("line %d: %s" % (number + 1, line.strip()[:300]))
    event = re.search(r"Test Case '(-\[[^\]]+\])' (started|passed|skipped)", line)
    if event:
        running = event.group(1) if event.group(2) == "started" else None
    if "ERROR: ThreadSanitizer" in line:
        # The first frame of this report, which must be complete
        frame = ""
        for other in lines[number + 1:]:
            if "ERROR: ThreadSanitizer" in other or "Restarting after unexpected exit" in other: break
            if re.search(r"#0 ", other):
                frame = other
                break
        if "ERROR: ThreadSanitizer: SEGV" not in line or not re.search(r"#0 (0x[0-9a-f]+ in )?__tsan::MetaMap::AllocBlock\(", frame):
            refuse("another crash, line %d: %s" % (number + 1, frame.strip()[:300] or "without a stack"))
        if not running:
            refuse("a crash outside of a test, line %d" % (number + 1))
        crashes += 1
        crashed.add(running)
        running = None
    if "Restarting after unexpected exit" in line:
        restarts += 1
        if restarts > crashes:
            refuse("the tests ended for another reason, line %d" % (number + 1))
    if line.startswith("Failing tests:"):
        failing = set()
    elif "** TEST FAILED **" in line:
        ended = True
    elif failing is not None and not ended and line.strip():
        failing.add(line.strip())

if not crashes: refuse("the log does not have it")
if not ended or not failing: refuse("the log has no list of the failed tests")
if failing != crashed: refuse("failed: %s, crashed: %s" % (sorted(failing), sorted(crashed)))
print("Only the known crash of Thread Sanitizer, in " + ", ".join(sorted(crashed)))
PYTHON
