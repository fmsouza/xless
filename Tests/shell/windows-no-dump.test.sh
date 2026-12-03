#!/usr/bin/env bash
# shellcheck disable=SC2016 # the patterns are PowerShell's, with its $ in them
# Tests/windows/no-dump.test.ps1 runs only on the windows-tests job, where Windows writes the dumps. What it decides is pinned here, on
# every system (#212): each kind of crash has a control that must leave a dump (none is let off), a dump is the one of the process that
# crashed and is read whole, the control is tried again before it is said to fail, and a dump that comes late is still found.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
script="$repo/Tests/windows/no-dump.test.ps1"
fail() { echo "FAIL: $*"; exit 1; }
export LC_ALL=C

code=$(grep -v '^[[:space:]]*#' "$script")
has() { grep -Eq -- "$1" <<<"$code" || fail "$2"; }

# The three kinds, and none whose control may write no dump.
has "foreach \(\\\$how in 'fault', 'trap', 'abort'\)" 'not the three kinds of crash'
if grep -Eq -- "-ne 'trap'|-eq 'trap'|-ne 'fault'|-ne 'abort'" <<<"$code"; then fail 'a kind of crash is let off its control'; fi
has 'writes no dump of' 'no failure for a control without a dump'

# A folder of its own for every crash: a dump that comes late is not taken for the next process's, nor deleted by it.
has 'ItemProperty -Path \$key -Name DumpFolder .*-Value \$folder' 'the dump folder is not set for each crash'
if grep -Eq 'Get-ChildItem \$dumps \| Remove-Item' <<<"$code"; then fail 'dumps are deleted between crashes'; fi

# Read whole: opened with no sharing, which fails while Windows still writes it.
has "\[IO.File\]::Open\(.*'None'\)" 'a dump is read without waiting for it to be written'

# The control is tried again; the secret side runs more than once; every folder is looked at again at the end.
has '\$attempts = 3' 'the control is not tried again'
has '\$secretRuns = 2' 'the secret side runs once'
has 'came late' 'no look at the folders at the end'

# What says why, when a control writes no dump: the probe's error output and Windows' own report of the crash.
has 'Get-WinEvent' 'nothing of Windows error reporting when a control fails'

# Windows PowerShell 5.1 reads a script without a BOM as ANSI: ASCII only. No automatic variable is assigned.
if LC_ALL=C grep -n '[^[:print:][:space:]]' "$script"; then fail 'a character that is not ASCII'; fi
if grep -Eiq '\$(pid|error|input|matches|args|host|home|event|eventargs|sender|foreach|switch|this|_)([[:space:]]*=[^=]|[[:space:]]+in[[:space:]])' <<<"$code"; then fail 'an automatic variable is assigned'; fi

echo "windows-no-dump.test.sh: ok"
