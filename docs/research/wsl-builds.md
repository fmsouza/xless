# Builds that the Windows xless starts in WSL 2

**Status: nothing of it has been run on a Windows desktop, and nothing of it signs.** This page is
[#200](https://github.com/fmsouza/xless/issues/200)'s: what is settled of a build that the Windows xless starts in a WSL 2
distribution of its own, what is not, and how each open question is settled. Facts read in WSL's source or in Microsoft's
documentation, and not tried, say so.

## The design

As #200 proposes it: xless makes a WSL 2 distribution of its own (`xless`), with interop, the drive mounts and the GPU off and a
user without `sudo`, and the Linux xless of the same version in it, root-owned. Projects live in it (`\\wsl.localhost\xless\…`).
`xless run` on Windows starts `wsl.exe` by its absolute path, with an environment made from nothing, and the Linux xless checks
every fact of the distribution before it builds. The Windows store stays the only store: its sealed file would cross on stdin, for
the steps that sign only, and the passphrase would be typed after the build, in another process.

What exists so far, and is tested on Linux, macOS and Windows runners (not in WSL itself, nor on a Windows desktop):

- **The facts of the distribution** (`WSLDistribution`, in XlessCore, which Windows builds): its name, its user `xless`, the Linux
  xless at `/opt/xless/bin/xless`, the `/etc/wsl.conf` it must have, the check of its registration on Windows, and the list of the
  questions below that keep it from signing (`WSLDistribution.unsettled`; `maySign` is true when the list is empty).
- **`/etc/wsl.conf` read strictly** (`WSLConf`): what WSL takes for certain is taken, the rest is not (a line that goes on with `\`
  makes the whole file unreadable, a BOM hides the first section, a later `true` undoes a `false`).
- **A project's path** (`WSLProjectPath`): `\\wsl.localhost\xless\…`, `\\wsl$\…` and their `\\?\UNC\` forms give the same Linux path; a
  drive (mapped or `subst` too), a share, another distribution, `..`, an empty name and a character that stands for another one
  in Linux (U+F000…U+F0FF) are refused.
- **The launch as data** (`WSLLaunch`, `WindowsCommandLine`): `wsl.exe` in the System32 that the system names (`GetSystemDirectoryW`,
  not `SystemRoot`), the arguments `--distribution xless --user xless --cd / --exec /opt/xless/bin/xless run --started-by-windows
  <project> --to finalize …`, no argument with a `"` or a control character, quoted by Microsoft's rule (checked against
  `CommandLineToArgvW` on Windows), and an environment of `SystemRoot` alone. **Nothing starts it yet:** `xless.exe` still imports
  nothing that starts a program (`scripts/windows-package.py`).
- **The Linux side** (`xless run --started-by-windows`, hidden): it checks every fact (`WSLBuildCheck`,
  [security.md](../security.md#a-build-started-by-windows)), then builds to `finalize` at most, with no secret, no store and nothing
  asked. It refuses anything past `finalize` while a question is open.
- **The probes** (`scripts/wsl-probe.ps1`, `scripts/wsl-probe.sh`) that settle the questions, and `wsl-probe.yml`, which runs the runner
  part on CI ([maintainers.md](../maintainers.md#windows)).

Not done: `xless setup` making the distribution (it needs an Ubuntu image pinned by a SHA-256 checked against its publisher's signed
list: none is in the repository), the Windows xless starting `wsl.exe` (a change to "xless starts no program there", with a test
on a Windows that has WSL 2), reading the registration, the signing, and Docker Engine in the distribution.

## To settle before it may sign

Each has its id in `WSLDistribution.unsettled`, and is answered by a section of the probe. "settled" in a `RESULT` line is the
answer that lets a build sign.

### drives-over-vsock

**The question.** Windows' drives are a 9P share on vsock. With the mounts off, can a process without privileges in the distribution
still open that share? xless starts its tools under a filter that refuses `AF_VSOCK` on a WSL kernel; does that close it for build
code that is not a tool of xless's?

**Why it matters.** A build that reaches the drives can write a program that Windows starts for you, and read every file of yours
there: the store's sealed file included.

**The probe.** `wsl-probe.sh drives-over-vsock <ports>`, as the user `xless`: whether a vsock socket can be made at all, what `ss
--vsock` shows, and whether anything at the host (CID 2) accepts a connection on those ports, on 50000-50010 or on the control's, and
answers 9P's `Tversion` there. **Control:** `wsl-probe.ps1` first imports the same image a second time, as
`xless-probe-<random>-control`, with automount on, keeps it running beside xless's (one VM holds both), and runs
`wsl-probe.sh drives-over-vsock-control` in it as root: the ports where 9P answers there are `<ports>`. **Settled:** no vsock socket
can be made by the user, or the control found 9P and nothing accepted, there or anywhere else. Nothing accepted without a control that
found 9P is `unknown`. It does not run under xless's filter: it says what code that is not a tool of xless's can do.

**Result:** not run.

### crash-dump

**The question.** WSL gives a crash to its own handler, which writes the dump to `wsl-crashes` in your Windows user's temporary
directory, as `wsl-crash-<time>-<pid>-<process>-<signal>.dmp`, every character but a letter, a digit, `.` and `-` made `_`
(`CrashDumpFolder` of `.wslconfig` puts it elsewhere; `WslCoreConfig.cpp` and `WslCoreVm.cpp` of microsoft/WSL at ceff1e9, read, not
tried). Does a core limit of 1 byte stop it?

**Why it matters.** The signing process holds secrets in clear; a dump of it on `C:` is outside WSL's memory.

**The probe.** `wsl-probe.sh crash <limit>` crashes a copy of `sh` named `xlessprobecrash` with SIGSEGV (`sh` itself where that copy
does not run) and says the name. `wsl-probe.ps1` runs `crash unlimited`, the control: it must leave a new dump of that name and signal
11 in `%TEMP%\wsl-crashes`, else the answer is `unknown`; then `crash 1`, and looks there again, 10 seconds after each. Nothing else
under `%TEMP%` counts. **Settled:** the control left a dump, and the limit of 1 byte none.

**Result:** not run.

### tty-with-piped-stdin

**The question.** When `wsl.exe`'s standard input is a pipe (as it would be for the sealed store) and its output the console, can
code in the distribution open `/dev/tty` and read what is typed there?

**Why it matters.** The passphrase is typed in that console after the build.

**The probe.** `wsl-probe.ps1`, in an interactive console only, runs `wsl-probe.sh tty <file>` with its script on stdin and stdout
left to the console. **Settled:** `/dev/tty` cannot be opened. Where there is no console the answer is `unknown no-console`.

**Result:** not run.

### runners

**The question.** Which of GitHub's Windows runners have a WSL 2 that can be used (`windows-2025` lists WSL, as unsupported)?

**Why it matters.** Without one, no test of a build started by Windows can run on CI, and the Windows xless starting `wsl.exe` would
ship tested only by hand.

**The probe.** `wsl-probe.ps1 -Runner` (`wsl-probe.yml`, on `windows-2022` and `windows-2025`): `wsl --version`, `wsl --status`,
whether virtualization is on, and whether `wsl --import` of a tar of one empty directory as WSL 2 works and is listed as version 2.
**Settled:** it is, on a runner.

**Result:** not settled. `wsl-probe.yml` on 2026-12-08 (run 48164150008, the pull request of this page):

- `windows-2022` (Windows 10.0.20348): the WSL that comes with Windows, without `--version`; `wsl --status` says "Default Version: 1"
  and that the kernel can be updated with `wsl --update`. `VirtualizationFirmwareEnabled=True`, `HypervisorPresent=True`. The import
  as WSL 2 fails: "WSL 2 requires an update to its kernel component". Not usable as it is; whether `wsl --update` on the runner makes it
  so is not tried.
- `windows-2025` (Windows 10.0.26100): WSL 3.0.5.0, kernel 6.18.58.1-1, WSLg 1.0.79, "Default Version: 2".
  `HypervisorPresent=True`; `VirtualizationFirmwareEnabled` varies with the host the job lands on (False in that run, True in run
  48164411801). The import of an empty tar is refused
  (`WSL_E_NOT_A_LINUX_DISTRO`, "The imported file is not a valid Linux distribution"): what WSL wants of a root file system is not known
  here, so whether a real image imports, and starts, there is still open. That is the next probe of this question.

## To settle before the Windows xless starts wsl.exe

Not in `WSLDistribution.unsettled`, as nothing starts `wsl.exe` yet; each is for the pull request that does.

### wsl-environment

Does `wsl.exe` start with an environment of `SystemRoot` alone? With none? `wsl-probe.ps1` starts every `wsl.exe` so, and says what
each gave.

### wsl-exec-arguments

Does `wsl.exe` hand on what follows `--exec` as `CommandLineToArgvW` splits it, or does its own reading of its command line differ? The
probe runs `printf '%s\0'` with the words of `WindowsCommandLineTests` (but `\\"\\`), quoted by .NET's `ArgumentList` (Microsoft's
rule, as `WindowsCommandLine` quotes, not xless's code itself), and compares the bytes. Until it is settled the launch refuses `"`
and control characters outright.

### system32-wsl

Is `System32\wsl.exe` the program to start, where WSL comes from the Store or from the MSI?

### gpu-off

Does `[gpu] enabled=false` take `/dev/dxg` and the `/usr/lib/wsl` mounts away, per distribution (read in Microsoft's documentation,
not tried)? The probe looks after writing the conf.

### registration

The values of `HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss\{GUID}` (`DistributionName`, `BasePath`, `Version`, `Flags`,
`DefaultUid`, as WSL's source names them, not tried), and whether `Flags` (`WSL_DISTRIBUTION_FLAGS`: interop 1, Windows' `PATH` 2,
drives 4) and `wsl.conf` both apply. `WSLDistribution.problems` checks them once they are read.

## Open, not blocking

- **WSLg** (`/mnt/wslg`): a Windows user's setting (`.wslconfig`, `guiApplications`), not a distribution's. Where it is on, its sockets
  are in reach of a build.
- **Networking:** in mirrored mode the services on Windows' `localhost` are the build's too.
- **The clipboard**, through WSLg.

## How to run the probe

On a Windows desktop with WSL 2, in PowerShell 7, not elevated, from a checkout:

```powershell
pwsh scripts/wsl-probe.ps1 -Image <rootfs file of a WSL image> -Sha256 <its SHA-256>
```

The image and its SHA-256 are yours to give: take an Ubuntu WSL image from its publisher, and its SHA-256 from the publisher's
signed checksum list. This page names none: none was checked for it. The probe checks the file against `-Sha256` before anything,
imports it as `xless-probe-<random>` under `%LOCALAPPDATA%\xless-probe`, writes xless's `/etc/wsl.conf`, adds the user `xless`,
runs every section (with `xless-probe-<random>-control` beside it for `drives-over-vsock`), and unregisters both again, whatever
happens. It prints `RESULT` and `INFO` lines.

## How to settle one

1. Paste the `RESULT` lines, with `wsl --version` and the image, in #200.
2. Delete the question's entry from `WSLDistribution.unsettled`, and from `signingWaitsForEveryUnsettledQuestion` in
   `WSLDistributionTests`.
3. Fill its **Result:** here: the date, the image, `wsl --version`, the lines.

When the list is empty, `maySign` is true and the run may sign; that is a pull request of its own, with the signing step.
