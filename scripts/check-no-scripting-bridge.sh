#!/bin/bash
set -euo pipefail

ROOT="${CHECK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

FOUND="$(grep -rnE 'ScriptingBridge|SBApplication|SBObject|SBElementArray|NSAppleScript|OSAScript|osascript' "$ROOT/Sources" "$ROOT/Package.swift" || true)"

if [ -n "$FOUND" ]; then
  echo "$FOUND" >&2
  echo "!! Neither Scripting Bridge nor AppleScript source is used in this repository: they turn a refused read into an empty value, hide the error number of an event, raise Objective-C exceptions that cannot be caught from Swift, and put values into script text." >&2
  echo "!! Send Apple events through UTMConnection (Sources/UTMMCPCore/AppleEvents.swift), build them from UTMTerms (UTMDictionary.swift) and read replies through EventUTMController (EventUTMController.swift)." >&2
  exit 1
fi

echo "    no Scripting Bridge and no AppleScript"
