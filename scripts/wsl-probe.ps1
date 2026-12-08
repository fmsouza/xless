# Settles on Windows what docs/research/wsl-builds.md asks before a build started by the Windows xless may sign (#200). For maintainers:
# PowerShell 7, nothing of it is shipped.
#   scripts/wsl-probe.ps1 -Image <rootfs.tar.gz> -Sha256 <hex>   imports the image as a distribution of its own, xless-probe-<random>,
#                                                                 under %LOCALAPPDATA%\xless-probe, made as xless's should be (its
#                                                                 /etc/wsl.conf, a user xless without sudo), and a control beside it
#                                                                 (xless-probe-<random>-control, Windows' drives mounted), runs the
#                                                                 probes in them and unregisters both again, whatever happens
#   scripts/wsl-probe.ps1 -Runner                                 what a CI runner has of WSL 2 (wsl-probe.yml): no image
# The image and its SHA-256 are the maintainer's to give, from the image's publisher: the repository pins neither. The file must have
# that SHA-256 before anything is done with it. Runs as the user, never elevated (-Runner excepted: a CI runner has no other kind).
# wsl.exe is started by its path in System32, with an environment of SystemRoot alone, and what goes to it on stdin is bytes.
# Prints one line per result, RESULT <id> <settled|not-settled|unknown> <detail> (scripts/wsl-probe.sh's form), and INFO lines.
#Requires -Version 7.0
[CmdletBinding()]
param([string]$Image = '', [string]$Sha256 = '', [switch]$Runner)
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# The /etc/wsl.conf of xless's distribution: WSLDistribution.wslConf, verbatim (WSLDistributionTests checks it).
$WslConf = @'
[interop]
enabled=false
appendWindowsPath=false
[automount]
enabled=false
mountFsTab=false
[gpu]
enabled=false
[user]
default=xless
'@
$WslConf = ($WslConf -replace "`r", '') + "`n"

$Wsl = Join-Path ([Environment]::SystemDirectory) 'wsl.exe'
$Script = Join-Path $PSScriptRoot 'wsl-probe.sh'

function Write-Result([string]$id, [string]$state, [string]$detail) {
    Write-Output ("RESULT $id $state " + ($detail -replace '[\r\n]+', ' ').Trim())
}

function Write-Info([string]$text) { Write-Output ('INFO ' + ($text -replace '[\r\n]+', ' | ').Trim()) }

# Bytes as text: wsl.exe writes its own messages in UTF-16, a Linux program what it writes (UTF-8 here).
function ConvertFrom-Output([byte[]]$bytes) {
    if ($bytes.Length -ge 2 -and $bytes[1] -eq 0) { return [Text.Encoding]::Unicode.GetString($bytes).Replace([string][char]0, '') }
    return [Text.Encoding]::UTF8.GetString($bytes)
}

# How wsl.exe is started: with these arguments (one each, quoted by .NET by Microsoft's rule) and an environment of SystemRoot alone
# (-Empty: none at all), stdin redirected.
function New-WslStart([string[]]$arguments, [switch]$Empty) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $Wsl
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.Environment.Clear()
    if (-not $Empty) { $info.Environment['SystemRoot'] = [Environment]::GetFolderPath('Windows') }
    $info.RedirectStandardInput = $true
    return $info
}

# Starts wsl.exe (New-WslStart); `input` goes to its stdin as bytes. -Console leaves stdout and stderr to the console. Returns TimedOut
# (it did not end in time, and was ended), Code (its exit code; $null when it timed out: wsl.exe's own -1 is an error of its), Bytes
# (stdout) and Text (stdout and stderr, as text).
function Invoke-Wsl([string[]]$arguments, [byte[]]$inputBytes = @(), [switch]$Empty, [switch]$Console, [int]$seconds = 120) {
    $info = New-WslStart $arguments -Empty:$Empty
    $info.RedirectStandardOutput = -not $Console
    $info.RedirectStandardError = -not $Console
    $process = [System.Diagnostics.Process]::Start($info)
    $out = New-Object System.IO.MemoryStream
    $err = New-Object System.IO.MemoryStream
    $reading = @()
    if (-not $Console) {
        $reading += $process.StandardOutput.BaseStream.CopyToAsync($out)
        $reading += $process.StandardError.BaseStream.CopyToAsync($err)
    }
    try {
        if ($inputBytes.Length -gt 0) { $process.StandardInput.BaseStream.Write($inputBytes, 0, $inputBytes.Length) }
        $process.StandardInput.Close()
    } catch [System.IO.IOException] {
        Write-Verbose "wsl.exe took no more input: $($_.Exception.Message)"
    }
    $code = $null
    $timedOut = -not $process.WaitForExit($seconds * 1000)
    if ($timedOut) { $process.Kill($true) } else { $code = $process.ExitCode }
    if ($reading.Count -gt 0) { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$reading, 10000) }
    $bytes = $out.ToArray()
    return [pscustomobject]@{ TimedOut = $timedOut; Code = $code; Bytes = $bytes; Text = ((ConvertFrom-Output $bytes) + (ConvertFrom-Output $err.ToArray())).Trim() }
}

# How a run of Invoke-Wsl ended, said.
function Format-Exit($run) { if ($run.TimedOut) { return 'timed out' } return "exit $($run.Code)" }

# The probe script, as bytes, LF only.
function Get-ProbeBytes() { return [Text.Encoding]::UTF8.GetBytes(([IO.File]::ReadAllText($Script) -replace "`r", '')) }

# A section of wsl-probe.sh in the distribution, as the build user, the script on stdin: its RESULT and CONTROL lines.
function Invoke-Section([string]$name, [string[]]$section, [string]$user = 'xless') {
    $run = Invoke-Wsl (@('--distribution', $name, '--user', $user, '--cd', '/', '--exec', '/bin/sh', '-s') + $section) (Get-ProbeBytes)
    $lines = @(($run.Text -split "`n") | Where-Object { $_ -like 'RESULT *' -or $_ -like 'CONTROL *' } | ForEach-Object { $_.Trim() })
    if ($lines.Count -eq 0) { Write-Info "wsl-probe.sh $($section -join ' '): $(Format-Exit $run): $($run.Text)" }
    return $lines
}

function Test-Elevated() {
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Where WSL writes the dump of a process that crashed in it: <the user's temporary directory>\wsl-crashes, named
# wsl-crash-<time>-<pid>-<process>-<signal>.dmp, what is neither a letter, a digit, "." nor "-" made "_" (WSL's WslCoreConfig.cpp and
# WslCoreVm.cpp). A CrashDumpFolder of .wslconfig is not looked at: the control then finds nothing, and nothing is told.
$CrashFolder = Join-Path $(if ($env:TEMP) { $env:TEMP } else { [IO.Path]::GetTempPath() }) 'wsl-crashes'

# The dumps there of a process of that name that SIGSEGV (11) ended.
function Get-CrashDump([string]$process) {
    $pattern = '^wsl-crash-\d+-\d+-(?:.*_)?' + [regex]::Escape($process) + '-11\.dmp$'
    return @(Get-ChildItem -LiteralPath $CrashFolder -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | ForEach-Object { $_.Name })
}

# wsl-probe.sh crash <limit> in the distribution, then the dumps of its process that are new 10 seconds later: Process, New, Lines.
function Invoke-Crash([string]$name, [string]$limit) {
    $before = @(Get-ChildItem -LiteralPath $CrashFolder -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $lines = @(Invoke-Section $name @('crash', $limit))
    $process = ''
    foreach ($line in $lines) { if ($line -match ' process=([A-Za-z0-9_.-]+) ') { $process = $Matches[1] } }
    Start-Sleep -Seconds 10
    $new = @(if ($process) { Get-CrashDump $process | Where-Object { $before -notcontains $_ } })
    return [pscustomobject]@{ Process = $process; New = $new; Lines = $lines }
}

# What this runner has of WSL 2: one RESULT runners line.
function Invoke-RunnerProbe() {
    if (-not (Test-Path -LiteralPath $Wsl)) { Write-Result 'runners' 'not-settled' "no $Wsl"; return }
    foreach ($what in @('--version', '--status')) {
        $run = Invoke-Wsl @($what) -seconds 60
        Write-Info "wsl.exe ${what}: $(Format-Exit $run): $($run.Text)"
    }
    $processor = @(Get-CimInstance Win32_Processor)[0]
    $system = Get-CimInstance Win32_ComputerSystem
    Write-Info "VirtualizationFirmwareEnabled=$($processor.VirtualizationFirmwareEnabled) HypervisorPresent=$($system.HypervisorPresent)"
    $name = 'xless-probe-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $temporary = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $dir = Join-Path $temporary $name
    New-Item -ItemType Directory -Path (Join-Path $dir 'empty') -Force | Out-Null
    $tar = Join-Path $dir 'empty.tar'
    try {
        # tar.exe is Windows' own.
        & (Join-Path ([Environment]::SystemDirectory) 'tar.exe') -cf $tar -C (Join-Path $dir 'empty') .
        if ($LASTEXITCODE -ne 0) { Write-Result 'runners' 'unknown' "tar.exe: exit $LASTEXITCODE"; return }
        $import = Invoke-Wsl @('--import', $name, (Join-Path $dir 'disk'), $tar, '--version', '2') -seconds 300
        Write-Info "wsl.exe --import $name (an empty tar, --version 2): $(Format-Exit $import): $($import.Text)"
        $list = Invoke-Wsl @('--list', '--verbose') -seconds 60
        Write-Info "wsl.exe --list --verbose: $(Format-Exit $list): $($list.Text)"
        $listed = @(($list.Text -split "`n") | Where-Object { $_ -match "^\*?\s*$([regex]::Escape($name))\s+\S+\s+2\s*$" })
        if ($import.Code -eq 0 -and $listed.Count -eq 1) {
            Write-Result 'runners' 'settled' "$env:ImageOS $([Environment]::OSVersion.Version): wsl --import of a WSL 2 distribution works"
        } else {
            Write-Result 'runners' 'not-settled' "$env:ImageOS $([Environment]::OSVersion.Version): wsl --import $(Format-Exit $import), listed as WSL 2: $($listed.Count -eq 1)"
        }
    } finally {
        $null = Invoke-Wsl @('--unregister', $name) -seconds 120
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Every probe, in a distribution of its own made from the image.
function Invoke-ImageProbe() {
    if (Test-Elevated) { throw 'wsl-probe.ps1: this terminal is elevated ("as administrator"): run it as the user who builds' }
    if (-not $Image -or -not (Test-Path -LiteralPath $Image -PathType Leaf)) { throw 'wsl-probe.ps1: -Image must be the rootfs file of a WSL image' }
    if ($Sha256 -notmatch '^[0-9A-Fa-f]{64}$') { throw "wsl-probe.ps1: -Sha256 must be the image's SHA-256, as its publisher gives it" }
    $actual = (Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash
    if ($actual -ne $Sha256.ToUpperInvariant()) { throw "wsl-probe.ps1: $Image has the SHA-256 $actual, not $Sha256" }
    Write-Info "image $Image, SHA-256 $actual"
    $wslVersion = Invoke-Wsl @('--version') -seconds 60
    Write-Info "wsl.exe --version: $($wslVersion.Text)"
    $name = 'xless-probe-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $dir = Join-Path (Join-Path $env:LOCALAPPDATA 'xless-probe') $name
    $controlName = "$name-control"
    $controlDir = Join-Path (Join-Path $env:LOCALAPPDATA 'xless-probe') $controlName
    $alive = $null
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    New-Item -ItemType Directory -Path $controlDir -Force | Out-Null
    try {
        $import = Invoke-Wsl @('--import', $name, $dir, $Image, '--version', '2') -seconds 600
        if ($import.Code -ne 0) { throw "wsl.exe --import: $(Format-Exit $import): $($import.Text)" }
        $root = @('--distribution', $name, '--user', 'root', '--cd', '/', '--exec')
        $conf = Invoke-Wsl ($root + @('/bin/sh', '-c', 'cat > /etc/wsl.conf && chmod 644 /etc/wsl.conf')) ([Text.Encoding]::UTF8.GetBytes($WslConf))
        if ($conf.Code -ne 0) { throw "writing /etc/wsl.conf: $(Format-Exit $conf): $($conf.Text)" }
        $user = Invoke-Wsl ($root + @('/usr/sbin/useradd', '--create-home', '--shell', '/bin/sh', 'xless'))
        if ($user.Code -ne 0) { throw "useradd xless: $(Format-Exit $user): $($user.Text)" }
        $null = Invoke-Wsl @('--terminate', $name)

        # wsl-environment: does wsl.exe start with SystemRoot alone, and with nothing?
        $alone = Invoke-Wsl @('--distribution', $name, '--exec', '/bin/true')
        $nothing = Invoke-Wsl @('--distribution', $name, '--exec', '/bin/true') -Empty
        $state = if ($alone.Code -eq 0) { 'settled' } else { 'not-settled' }
        Write-Result 'wsl-environment' $state "SystemRoot alone: $(Format-Exit $alone); nothing: $(Format-Exit $nothing) $($nothing.Text)"

        # wsl-exec-arguments: what follows --exec comes to the program as CommandLineToArgvW splits it (WindowsCommandLineTests' words,
        # with .NET's quoting of ArgumentList, not xless's WindowsCommandLine: what it settles is wsl.exe's splitting)
        $words = @('a b', 'a\\', 'a\"b', 'a b\\', '--user root', '', "`t", ([string][char]0xE9 + ' ' + [char]0xFC), '\', 'x')
        $echo = Invoke-Wsl (@('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/usr/bin/printf', '%s\0') + $words)
        $expected = [Text.Encoding]::UTF8.GetBytes((($words | ForEach-Object { $_ + [char]0 }) -join ''))
        $same = $echo.Code -eq 0 -and [Convert]::ToBase64String($echo.Bytes) -eq [Convert]::ToBase64String($expected)
        $state = if ($same) { 'settled' } else { 'not-settled' }
        Write-Result 'wsl-exec-arguments' $state "$(Format-Exit $echo); $($echo.Bytes.Length) bytes, $($expected.Length) expected"

        $facts = @(Invoke-Section $name @('facts'))
        $facts | ForEach-Object { Write-Output $_ }
        $gpu = @($facts | Where-Object { $_ -like 'RESULT gpu settled*' -or $_ -like 'RESULT mounts settled*' })
        $state = if ($gpu.Count -eq 2) { 'settled' } else { 'not-settled' }
        Write-Result 'gpu-off' $state 'no /dev/dxg and nothing of Windows mounted, after [gpu] enabled=false'

        # crash-dump: the control (no core limit) must leave a dump of the process that crashed in WSL's folder, else nothing is told
        $control = Invoke-Crash $name 'unlimited'
        $control.Lines | ForEach-Object { Write-Output $_ }
        if ($control.New.Count -eq 0) {
            Write-Result 'crash-dump' 'unknown' "the control (core limit unlimited) left no dump of process $($control.Process) in $CrashFolder"
        } else {
            $limited = Invoke-Crash $name '1'
            $limited.Lines | ForEach-Object { Write-Output $_ }
            $state = if ($limited.Process -ne $control.Process) { 'unknown' } elseif ($limited.New.Count -eq 0) { 'settled' } else { 'not-settled' }
            Write-Result 'crash-dump' $state "control left $($control.New -join ', '); with a core limit of 1 byte: $($limited.New -join ', ')"
        }

        # tty-with-piped-stdin: stdin a pipe (the script), stdout the console
        if ([Environment]::UserInteractive -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected) {
            $file = '/tmp/xless-probe-tty'
            $null = Invoke-Wsl @('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/bin/sh', '-s', 'tty', $file) (Get-ProbeBytes) -Console
            $read = Invoke-Wsl @('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/bin/cat', $file)
            $line = @(($read.Text -split "`n") | Where-Object { $_ -like 'RESULT *' })
            if ($line.Count -eq 1) { Write-Output $line[0].Trim() } else { Write-Result 'tty-with-piped-stdin' 'unknown' "no result: $($read.Text)" }
        } else { Write-Result 'tty-with-piped-stdin' 'unknown' 'no-console' }

        # drives-over-vsock: the control first, in a distribution of its own from the same image with Windows' drives mounted (kept
        # running meanwhile, in the same VM): where 9P answers there is where the probe in xless's distribution must find nothing.
        $import = Invoke-Wsl @('--import', $controlName, $controlDir, $Image, '--version', '2') -seconds 600
        if ($import.Code -ne 0) { throw "wsl.exe --import (the control): $(Format-Exit $import): $($import.Text)" }
        $controlConf = [Text.Encoding]::UTF8.GetBytes("[automount]`nenabled=true`n[interop]`nenabled=false`n")
        $conf = Invoke-Wsl @('--distribution', $controlName, '--user', 'root', '--cd', '/', '--exec', '/bin/sh', '-c', 'cat > /etc/wsl.conf') $controlConf
        if ($conf.Code -ne 0) { throw "writing the control's /etc/wsl.conf: $(Format-Exit $conf): $($conf.Text)" }
        $null = Invoke-Wsl @('--terminate', $controlName)
        $alive = [System.Diagnostics.Process]::Start((New-WslStart @('--distribution', $controlName, '--user', 'root', '--cd', '/', '--exec', '/bin/sleep', '600')))
        Start-Sleep -Seconds 5
        $found = @(Invoke-Section $controlName @('drives-over-vsock-control') 'root')
        $found | ForEach-Object { Write-Info $_ }
        $ports = @()
        foreach ($line in $found) { if ($line -match '^CONTROL drives-over-vsock (\d+(?:,\d+)*) ') { $ports = @($Matches[1]) } }
        Invoke-Section $name (@('drives-over-vsock') + $ports) | ForEach-Object { Write-Output $_ }
    } finally {
        if ($alive -and -not $alive.HasExited) { $alive.Kill($true) }
        foreach ($each in @(@($name, $dir), @($controlName, $controlDir))) {
            $null = Invoke-Wsl @('--unregister', $each[0]) -seconds 120
            Remove-Item -LiteralPath $each[1] -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

if ($Runner) { Invoke-RunnerProbe } else { Invoke-ImageProbe }
