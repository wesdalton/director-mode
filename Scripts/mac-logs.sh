#!/bin/bash
log show --last 4h --style compact --predicate 'process == "Director Mode"' 2>/dev/null | grep -v '^Timestamp' > /tmp/director-mac.log
wc -l /tmp/director-mac.log
grep -iE "fatal|executor|assert|isolat|precondition|crash|exception|terminat|SIGTRAP|brk|Thread|error" /tmp/director-mac.log | grep -viE "BackgroundTask|ProcessWorkspace|runningboard|GSFont" | tail -40
echo "--- first/last lines"
head -3 /tmp/director-mac.log; tail -15 /tmp/director-mac.log
ls -lt ~/Library/Logs/DiagnosticReports | grep -i director | head
