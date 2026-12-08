# Settles on Windows what docs/research/wsl-builds.md asks before a build started by the Windows xless may sign (#200). For maintainers:
# PowerShell 7, nothing of it is shipped.
#   scripts/wsl-probe.ps1 -Image <rootfs.tar.gz> -Sha256 <hex>   imports the image as a distribution of its own, xless-probe-<random>,
#                                                                 under %LOCALAPPDATA%\xless-probe, made as xless's should be (its
#                                                                 /etc/wsl.conf, a user xless without sudo), runs the probes in it and
#                                                                 unregisters it again, whatever happens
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

# Starts wsl.exe with these arguments (one each, quoted by .NET by Microsoft's rule) and an environment of SystemRoot alone (-Empty:
# none at all); `input` goes to its stdin as bytes. -Console leaves stdout and stderr to the console. Returns Code (-1: it did not end
# in time, and was ended), Bytes (stdout) and Text (stdout and stderr, as text).
function Invoke-Wsl([string[]]$arguments, [byte[]]$inputBytes = @(), [switch]$Empty, [switch]$Console, [int]$seconds = 120) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $Wsl
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.Environment.Clear()
    if (-not $Empty) { $info.Environment['SystemRoot'] = [Environment]::GetFolderPath('Windows') }
    $info.RedirectStandardInput = $true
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
    $code = -1
    if ($process.WaitForExit($seconds * 1000)) { $code = $process.ExitCode } else { $process.Kill($true) }
    if ($reading.Count -gt 0) { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$reading, 10000) }
    $bytes = $out.ToArray()
    return [pscustomobject]@{ Code = $code; Bytes = $bytes; Text = ((ConvertFrom-Output $bytes) + (ConvertFrom-Output $err.ToArray())).Trim() }
}

# The probe script, as bytes, LF only.
function Get-ProbeBytes() { return [Text.Encoding]::UTF8.GetBytes(([IO.File]::ReadAllText($Script) -replace "`r", '')) }

# A section of wsl-probe.sh in the distribution, as the build user, the script on stdin: its RESULT lines.
function Invoke-Section([string]$name, [string[]]$section, [string]$user = 'xless') {
    $run = Invoke-Wsl (@('--distribution', $name, '--user', $user, '--cd', '/', '--exec', '/bin/sh', '-s') + $section) (Get-ProbeBytes)
    $lines = @(($run.Text -split "`n") | Where-Object { $_ -like 'RESULT *' } | ForEach-Object { $_.Trim() })
    if ($lines.Count -eq 0) { Write-Info "wsl-probe.sh $($section -join ' '): exit $($run.Code): $($run.Text)" }
    return $lines
}

function Test-Elevated() {
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Files under %TEMP%, by path and time: what a crash may leave there.
function Get-TempFile() {
    $found = @{}
    Get-ChildItem -LiteralPath $env:TEMP -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $found["$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)"] = $true }
    return $found
}

function Get-NewTempFile($before) { return @((Get-TempFile).Keys | Where-Object { -not $before.ContainsKey($_) } | ForEach-Object { ($_ -split '\|')[0] }) }

# What this runner has of WSL 2: one RESULT runners line.
function Invoke-RunnerProbe() {
    if (-not (Test-Path -LiteralPath $Wsl)) { Write-Result 'runners' 'not-settled' "no $Wsl"; return }
    foreach ($what in @('--version', '--status')) {
        $run = Invoke-Wsl @($what) -seconds 60
        Write-Info "wsl.exe ${what}: exit $($run.Code): $($run.Text)"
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
        Write-Info "wsl.exe --import $name (an empty tar, --version 2): exit $($import.Code): $($import.Text)"
        $list = Invoke-Wsl @('--list', '--verbose') -seconds 60
        Write-Info "wsl.exe --list --verbose: exit $($list.Code): $($list.Text)"
        $listed = @(($list.Text -split "`n") | Where-Object { $_ -match "^\*?\s*$([regex]::Escape($name))\s+\S+\s+2\s*$" })
        if ($import.Code -eq 0 -and $listed.Count -eq 1) {
            Write-Result 'runners' 'settled' "$env:ImageOS $([Environment]::OSVersion.Version): wsl --import of a WSL 2 distribution works"
        } else {
            Write-Result 'runners' 'not-settled' "$env:ImageOS $([Environment]::OSVersion.Version): wsl --import exit $($import.Code), listed as WSL 2: $($listed.Count -eq 1)"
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
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    try {
        $import = Invoke-Wsl @('--import', $name, $dir, $Image, '--version', '2') -seconds 600
        if ($import.Code -ne 0) { throw "wsl.exe --import: exit $($import.Code): $($import.Text)" }
        $root = @('--distribution', $name, '--user', 'root', '--cd', '/', '--exec')
        $conf = Invoke-Wsl ($root + @('/bin/sh', '-c', 'cat > /etc/wsl.conf && chmod 644 /etc/wsl.conf')) ([Text.Encoding]::UTF8.GetBytes($WslConf))
        if ($conf.Code -ne 0) { throw "writing /etc/wsl.conf: exit $($conf.Code): $($conf.Text)" }
        $user = Invoke-Wsl ($root + @('/usr/sbin/useradd', '--create-home', '--shell', '/bin/sh', 'xless'))
        if ($user.Code -ne 0) { throw "useradd xless: exit $($user.Code): $($user.Text)" }
        $null = Invoke-Wsl @('--terminate', $name)

        # wsl-environment: does wsl.exe start with SystemRoot alone, and with nothing?
        $alone = Invoke-Wsl @('--distribution', $name, '--exec', '/bin/true')
        $nothing = Invoke-Wsl @('--distribution', $name, '--exec', '/bin/true') -Empty
        $state = if ($alone.Code -eq 0) { 'settled' } else { 'not-settled' }
        Write-Result 'wsl-environment' $state "SystemRoot alone: exit $($alone.Code); nothing: exit $($nothing.Code) $($nothing.Text)"

        # wsl-exec-arguments: what follows --exec comes to the program as CommandLineToArgvW splits it (WSLLaunchTests' list)
        $words = @('a b', 'a\\', 'a\"b', 'a b\\', '--user root', '', "`t", ([string][char]0xE9 + ' ' + [char]0xFC), '\', 'x')
        $echo = Invoke-Wsl (@('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/usr/bin/printf', '%s\0') + $words)
        $expected = [Text.Encoding]::UTF8.GetBytes((($words | ForEach-Object { $_ + [char]0 }) -join ''))
        $same = $echo.Code -eq 0 -and [Convert]::ToBase64String($echo.Bytes) -eq [Convert]::ToBase64String($expected)
        $state = if ($same) { 'settled' } else { 'not-settled' }
        Write-Result 'wsl-exec-arguments' $state "exit $($echo.Code); $($echo.Bytes.Length) bytes, $($expected.Length) expected"

        $facts = @(Invoke-Section $name @('facts'))
        $facts | ForEach-Object { Write-Output $_ }
        $gpu = @($facts | Where-Object { $_ -like 'RESULT gpu settled*' -or $_ -like 'RESULT mounts settled*' })
        $state = if ($gpu.Count -eq 2) { 'settled' } else { 'not-settled' }
        Write-Result 'gpu-off' $state 'no /dev/dxg and nothing of Windows mounted, after [gpu] enabled=false'

        # crash-dump: the control (no core limit) must leave a new file under %TEMP%, else nothing is told
        $before = Get-TempFile
        Invoke-Section $name @('crash', 'unlimited') | ForEach-Object { Write-Output $_ }
        Start-Sleep -Seconds 10
        $control = @(Get-NewTempFile $before)
        if ($control.Count -eq 0) { Write-Result 'crash-dump' 'unknown' 'the control (core limit unlimited) left no new file under %TEMP%' }
        else {
            $before = Get-TempFile
            Invoke-Section $name @('crash', '1') | ForEach-Object { Write-Output $_ }
            Start-Sleep -Seconds 10
            $left = @(Get-NewTempFile $before)
            $state = if ($left.Count -eq 0) { 'settled' } else { 'not-settled' }
            Write-Result 'crash-dump' $state "control left $($control -join ', '); with a core limit of 1 byte: $($left -join ', ')"
        }

        # tty-with-piped-stdin: stdin a pipe (the script), stdout the console
        if ([Environment]::UserInteractive -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected) {
            $file = '/tmp/xless-probe-tty'
            $null = Invoke-Wsl @('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/bin/sh', '-s', 'tty', $file) (Get-ProbeBytes) -Console
            $read = Invoke-Wsl @('--distribution', $name, '--user', 'xless', '--cd', '/', '--exec', '/bin/cat', $file)
            $line = @(($read.Text -split "`n") | Where-Object { $_ -like 'RESULT *' })
            if ($line.Count -eq 1) { Write-Output $line[0].Trim() } else { Write-Result 'tty-with-piped-stdin' 'unknown' "no result: $($read.Text)" }
        } else { Write-Result 'tty-with-piped-stdin' 'unknown' 'no-console' }

        Invoke-Section $name @('drives-over-vsock') | ForEach-Object { Write-Output $_ }
    } finally {
        $null = Invoke-Wsl @('--unregister', $name) -seconds 120
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($Runner) { Invoke-RunnerProbe } else { Invoke-ImageProbe }
