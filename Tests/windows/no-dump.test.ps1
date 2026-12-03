# A process that read a secret leaves nothing of its memory when it crashes: no dump where Windows is told to write one of every crash
# (LocalDumps, which an administrator sets: run this as one, on a machine that is thrown away). Windows only.
#   pwsh Tests/windows/no-dump.test.ps1 <XlessWindowsProbe.exe>
# Tests/shell/windows-no-dump.test.sh pins what this decides, on every system.
param([Parameter(Mandatory = $true)][string]$Probe)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$probe = (Resolve-Path $Probe).Path
$name = Split-Path -Leaf $probe
$reporting = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting'
$key = "$reporting\LocalDumps\$name"
$work = Join-Path ([IO.Path]::GetTempPath()) ("xless-dumps-" + [Guid]::NewGuid())
# How long a dump may take to be written after its process has ended: about a second on CI, where it took longer once (#212).
$wait = 15
# The open process's crash is the control, and Windows' error reporting has once written no dump of one (#212): it is tried again before
# this machine is said to write none. The secret process's crash is what is tested, and runs more than once.
$attempts = 3
$secretRuns = 2
$crashes = New-Object 'Collections.Generic.List[object]'
$failures = 0

function Fail([string]$why) {
    Write-Host "FAIL: $why"
    $script:failures++
}

# The first dump in a folder that Windows has finished writing (it is opened with no sharing, which fails while it is written): its path
# and its bytes, or $null.
function Get-Dump([string]$folder) {
    foreach ($file in @(Get-ChildItem -LiteralPath $folder -Filter *.dmp)) {
        try { $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', 'None') }
        catch { continue }
        try {
            if ($stream.Length -eq 0) { continue }
            $copy = New-Object IO.MemoryStream
            $stream.CopyTo($copy)
            return @{ Path = $file.FullName; Bytes = $copy.ToArray() }
        } finally { $stream.Dispose() }
    }
    return $null
}

# One run, in a dump folder of its own: a dump that comes late is not taken for the next run's, nor deleted by it. Its exit code and its
# dump ($null when none was written in $wait seconds).
function Crash([string]$mode, [string]$how) {
    $folder = Join-Path $work ("{0}-{1}-{2}" -f ($crashes.Count + 1), $mode, $how)
    New-Item -ItemType Directory $folder | Out-Null
    New-ItemProperty -Path $key -Name DumpFolder -PropertyType ExpandString -Value $folder -Force | Out-Null
    $since = Get-Date
    $process = Start-Process -FilePath $probe -ArgumentList $mode, $how -NoNewWindow -Wait -PassThru -RedirectStandardOutput "$folder.out" -RedirectStandardError "$folder.err"
    if (-not ((Get-Content -Raw "$folder.out" -ErrorAction SilentlyContinue) -match 'ready')) { Fail "$mode $how did not come to its crash" }
    # An error report is written by another process.
    $deadline = (Get-Date).AddSeconds($wait)
    $dump = Get-Dump $folder
    while (-not $dump -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 250
        $dump = Get-Dump $folder
    }
    $run = @{ Mode = $mode; How = $how; Code = $process.ExitCode; Dump = $dump; Folder = $folder; Since = $since }
    $crashes.Add($run)
    return $run
}

# What there is to say of a run that left no dump: what the probe wrote, and what Windows' error reporting says of it.
function Show-Why($run) {
    $said = Get-Content -Raw "$($run.Folder).err" -ErrorAction SilentlyContinue
    if ($said) { Write-Host "  the probe said: $($said.Trim() -replace '\s+', ' ')" }
    foreach ($still in @(Get-Process WerFault, WerFaultSecure -ErrorAction SilentlyContinue)) { Write-Host "  still running: $($still.Name) $($still.Id)" }
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Windows Error Reporting', 'Application Error'; StartTime = $run.Since } -ErrorAction Stop |
            Where-Object { $_.Message -like "*$name*" } | Sort-Object TimeCreated)
        foreach ($report in $events) { Write-Host ("  {0:HH:mm:ss.fff} {1} {2}: {3}" -f $report.TimeCreated, $report.ProviderName, $report.Id, ($report.Message -replace '\s+', ' ')) }
        if ($events.Count -eq 0) { Write-Host "  Windows error reporting says nothing of $name" }
    } catch { Write-Host "  Windows error reporting says nothing: $($_.Exception.Message)" }
}

New-Item -ItemType Directory $work | Out-Null
New-Item -Path $key -Force | Out-Null
try {
    New-ItemProperty -Path $key -Name DumpType -PropertyType DWord -Value 2 -Force | Out-Null
    # fault: an access violation (c0000005). trap: a Swift fatal error, a ud2 (c000001d, an illegal instruction), which Windows reports as any
    # other crash. abort: abort(), a fast fail (c0000409) in the open process and exit code 3 in the secret one.
    foreach ($how in 'fault', 'trap', 'abort') {
        # The test means something: as any other process, this one leaves a dump with the secret in it.
        $open = $null
        $attempt = 0
        while ($attempt -lt $attempts) {
            $attempt++
            $open = Crash 'open' $how
            if ($open.Code -eq 0) { Fail "$how`: exit code 0" }
            if ($open.Dump) { break }
            Write-Host "$how`: the open process left no dump in $wait s (attempt $attempt of $attempts)"
            Show-Why $open
        }
        if ($open.Dump) {
            $text = [Text.Encoding]::GetEncoding(28591).GetString($open.Dump.Bytes)
            if ($text.IndexOf('XLESS-SECRET-' + 'MARGLE', [StringComparison]::Ordinal) -lt 0) { Fail "$how`: the dump of the open process has not its memory" }
        }
        else { Fail "$how`: this machine writes no dump of an open process's crash ($attempts attempts)" }
        $secrets = @()
        foreach ($i in 1..$secretRuns) {
            $secret = Crash 'secret' $how
            if ($secret.Dump) { Fail "$how`: a process that read a secret left a dump (run $i)" }
            if ($secret.Code -eq 0) { Fail "$how`: exit code 0" }
            $secrets += $secret
        }
        Write-Host ("{0}: open {1:x8}, dump {2} (attempt {3}); secret {4}, dump {5}" -f $how, $open.Code, [bool]$open.Dump, $attempt,
            (($secrets | ForEach-Object { '{0:x8}' -f $_.Code }) -join ' '), (($secrets | ForEach-Object { [bool]$_.Dump }) -join ' '))
    }
    # Every folder again, once the last report has had its time: a dump that came after its run's wait is one all the same.
    foreach ($run in $crashes) {
        if ($run.Dump) { continue }
        $late = @(Get-ChildItem -LiteralPath $run.Folder -Filter *.dmp)
        if ($late.Count -eq 0) { continue }
        $after = ($late[0].LastWriteTime - $run.Since).TotalSeconds
        Write-Host ("{0} {1}: a dump came late, {2:n1} s after the run started" -f $run.Mode, $run.How, $after)
        if ($run.Mode -eq 'secret') { Fail "$($run.How)`: a process that read a secret left a dump, late" }
    }
} finally {
    Remove-Item -Path $key -Recurse
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue # a report may still be writing in it
}
if ($failures -gt 0) { exit 1 }
Write-Host 'ok'
exit 0
