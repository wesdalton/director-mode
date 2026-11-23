#!/bin/bash
for d in 60F2D4E6-5A08-4C20-9B87-E83C8F94274E 0761FC94-9A01-404E-92EF-21AD99041CF9; do
  echo "== $d"
  xcrun simctl spawn $d log show --last 3h --style compact --predicate 'process == "Director Mode" AND (messageType == fault OR eventMessage CONTAINS[c] "fatal" OR eventMessage CONTAINS[c] "assert" OR eventMessage CONTAINS[c] "executor" OR eventMessage CONTAINS[c] "crash" OR eventMessage CONTAINS[c] "precondition")' 2>/dev/null | grep -v '^Timestamp' | tail -30
done
echo "== crash logs in sim"
find ~/Library/Developer/CoreSimulator/Devices/*/data/Library/Logs/CrashReporter -name '*Director*' -mmin -240 2>/dev/null | head
find ~/Library/Logs/DiagnosticReports -name '*Director*' -mmin -240 2>/dev/null | head
