# Troubleshooting

xless errors read `[stage] cause — fix`: the last part says what to do. Exit codes: 2 is `xless run`'s own
(arguments, a missing file or secret), 10 config, 11 SDK and `xless setup`, 19 prepare, 12 build, 13 assets,
14 finalize, 15 sign (24 when it needs changes on the account and
[provisioning updates are off](signing-and-testflight.md#what-sign-changes-on-the-account)), 16 package, 17 upload ([pipeline.md](pipeline.md#stages)); the Apple account commands exit 20
(`xless release submit` also 21 and 22), `xless secrets` exits 10 ([below](#apple-account-commands)), and any command
that would have to ask something with `--no-input` exits 23; `xless upgrade` exits 25. Tauri and React Native apps have
their own tables: [tauri.md](tauri.md#troubleshooting), [react-native.md](react-native.md#troubleshooting).

## Installing

| Symptom | What to do |
|---|---|
| `xless: command not found` after the install | `~/.local/bin` is not on your `PATH` in this shell. Open a new terminal (many Linux systems add `~/.local/bin` at login once it exists), or run the `export PATH=…` line the installer printed. If a new terminal still cannot find `xless`, add that line to your shell's startup file (`~/.bashrc`, `~/.zshrc` or `~/.profile`). |
| `unsupported OS` or `unsupported architecture` | Releases exist for Linux and for macOS 14 or later, on x86_64 and arm64, and for Windows ([with another line](native-install.md#windows)). Elsewhere, use a Linux VM or container. |
| `xless needs macOS 14 or later` | Update macOS, or use a Linux VM or container. |
| `the latest release lists no macos … tarball` or `SHA256SUMS does not list xless-…-macos-…` | That release is older than the first one for macOS. Install a newer one (drop `XLESS_VERSION`). |
| macOS: `"xless" was not opened`, `cannot be opened because the developer cannot be verified` | The program was unpacked from a tarball that a browser downloaded, which macOS marks. Install it with the install line above, which checks the checksum; `curl` and `tar` leave no mark. |
| Windows: `this terminal is elevated` | Open a PowerShell that is not "as administrator", and run the line there: xless installs for the user who runs it, and needs no administrator. |
| Windows: `running scripts is disabled on this system` | That is about a script *file*. The install line runs no file: use it as it is written ([native-install.md](native-install.md#windows)). |
| Windows: `this Windows lacks vcruntime140…` from the installer, `VCRUNTIME140.dll was not found`, or xless ends at once with `-1073741515` | The Visual C++ runtime of Microsoft, or a part of it, is missing: `winget install Microsoft.VCRedist.2015+.x64`. A copy of its DLLs beside your project or on `PATH` is not taken. |
| Windows: `xless` is not recognized after the install | Open a new terminal: those that were open have the old `PATH`. |
| Windows: `… is no console`, `there is no terminal to ask …` | xless asks on a console, never on standard input: use Windows Terminal, or `winpty xless …` in an old Git Bash. PowerShell ISE has none. |
| Windows: what you type is not shown, after xless was ended at a question for a secret (Task Manager, `taskkill /F`) | Nothing could give the console its echo back. Close it and open another. |
| Windows: the secret store's directory is refused | The message names what it found. The store is your own, on a local drive that keeps access lists (NTFS): nothing above it but your profile should decide who may open it. xless repairs nothing: correct it, or move the store with `XDG_DATA_HOME` to a directory that only you may write ([security.md](security.md#windows)). |
| Windows, `backend: windows`: `this logon session has no credentials of a user who signed in`, `your Windows profile is not loaded here` | OpenSSH, a service or a task: Windows opens the store's key only where you signed in. Run xless at the computer or over Remote Desktop, or use `secrets: { backend: vault }` there ([secrets.md](secrets.md#keeping-the-secrets-with-windows-own-key-dpapi-and-credential-manager)). |
| Windows, `backend: windows`: `Windows cannot reach your account's DPAPI master key` | Sign in at the computer with your password. After a password reset (not a change) the key is lost: move `secrets-windows.vault` aside and import the keys again. |
| Windows, `backend: windows`: `Windows Credential Manager has no xless:vault-data-key` | The key was removed, or this is another account or computer: sign in as the user who made the store, or move `secrets-windows.vault` aside and import the keys again. |
| Windows, `backend: windows`: `Windows Credential Manager has xless:vault-data-key, the key of the store …, but there is no …` | xless does not make a new store over another's key. Put that store's file back; if it is gone for good, remove `xless:vault-data-key` in Control Panel → Credential Manager → Windows Credentials, and run again. |
| `sha256 mismatch …; nothing was installed` | The download was damaged or changed. Run the install line again; if it keeps failing, report it. |
| `[upgrade] …` (exit 25) | `xless upgrade` stopped before it replaced anything, or put the previous xless back; the message says why and what to do. Each refusal ([install.md](install.md#upgrade)) names the install line that works instead. |
| `[upgrade] the provenance attestation of … does not check out` | `gh attestation verify` refused a file of the release: nothing was replaced. Run it again; if it stays, report it, and do not install that release by hand. |
| `xless … is out (you have …): xless upgrade` after a command | A newer release is out ([install.md](install.md#a-newer-release)). `XLESS_NO_UPDATE_CHECK=1`, or `update: { check: never }` in config.yml, turns it off. |
| `docker is not installed` | Only `--docker` needs Docker: [build.md](build.md#in-docker). |
| `[sdk] this xless is <x.y.z>, but its share directory … is from xless <a.b.c>` (exit 11) | The `xless` binary and its support files (`share/xless`: the scripts, Dockerfiles and pinned versions it uses) come from different releases, for example because only the binary was replaced. `xless setup`, `xless run`, `xless docker`, `xless sdk meta` and `xless sdk export` refuse to run that way. Install one release of both: run the install line again (with `XLESS_VERSION=<x.y.z>` for the binary's release, and your `XLESS_PREFIX` if you installed elsewhere; the error prints the command). If the share is named `(XLESS_SHARE)`, that variable chose it: unset it, or point it at the binary's release's share directory. A source build (`0.0.0-dev`) uses its own checkout: `XLESS_SHARE=<the checkout>`. `XLESS_ALLOW_SHARE_MISMATCH=1` goes on anyway, with a warning; meant for developing xless itself. |
| `… records no release (no VERSION file, no XLESS_VERSION in versions.env)` or `xless's share directory … does not exist` | The share directory is not a release's or a checkout's (each release's share holds a `VERSION` file). Reinstall, or point `XLESS_SHARE` at a release's share directory or a source checkout. |

To install a given release, set `XLESS_VERSION`; to install somewhere else, set `XLESS_PREFIX` (or pass `--prefix`):

```sh
curl -fsSL https://github.com/fmsouza/xless/releases/latest/download/install.sh | XLESS_VERSION=v0.1.0 XLESS_PREFIX=$HOME/opt/xless sh
```

`xless upgrade` ([install.md](install.md#upgrade)), or running the install line again, upgrades xless in place: the binary and `share/xless` together (a
[secret store](secrets.md) in `share/xless/vault`, where it is with the default prefix, is kept). xless checks that the two
come from the same release (the share's `VERSION` file) whenever it reads the share.

## `xless xcode download`

| Symptom | What to do |
|---|---|
| `signing in to Apple needs an interactive terminal` | Run it in a terminal (not through a pipe, `nohup` or a CI job). It never reads the Apple ID, password or code from anywhere else. |
| `Apple refused the Apple ID or password` | Check them and run it again. A few failed attempts can lock the Apple ID. |
| `Apple says the Apple ID is locked` | Unlock it at <https://iforgot.apple.com>, then run it again. |
| `Apple did not accept the verification code 3 times` | Run it again and type the newest code; with `sms` at the code prompt the code comes by text message instead. |
| `… old two-step verification …` | xless supports two-factor codes and security keys only. Turn on two-factor authentication for the Apple ID, or download in a browser. |
| `… security key …` (none connected, `permission denied`, not registered, busy with another program, unplugged, not touched in time, PIN) | See [Signing in with a security key](apple-account.md#signing-in-with-a-security-key): a USB key registered with the Apple ID, that your user may open (a udev rule on Linux, Input Monitoring on macOS), touched when asked. |
| `Apple refused the download list …`, `Apple wants this Apple ID to accept new terms …` | Sign in once at <https://developer.apple.com/download/all/> in a browser, accept the agreement it shows, and run it again. |
| `Apple offers no Xcode …` | Use the name Apple lists: `xless xcode download --list`. |
| `Apple did not authorise the download of …` | Check in a browser that the Apple ID can download that file, then run it again. |
| `… is incomplete`, `could not reach Apple …`, `N of M Xcode downloads failed: …`, or the download stopped | Each file was already retried twice. Run the same command again: finished `.xip`s are kept and each `.part` file resumes. |
| `… is larger than Apple listed …` | The `.part` was deleted; run it again to download that file from the start. |
| `Apple resumed … at the wrong place …` | Nothing wrong was kept: the `.part` was deleted and the file was retried from the start. If it still fails, run it again. |
| `… is not an Xcode .xip` (an existing file) | A file of that name that is not a `.xip` is in the output directory. Move it away. |

## In WSL

The tools that xless starts on the kernel of WSL get no socket of Windows', and cannot get more rights than you have
([why, and what that does not close](security.md#in-wsl)). In a build:

| Symptom | What to do |
|---|---|
| `sudo: … the "no new privileges" flag is set …`, `effective uid is not 0`, a program installed with snap does not start, `ping` or `newuidmap` is refused | A build cannot become another user there. Do what needs it before the run; install the tool without snap. |
| A `.exe` (`git-credential-manager.exe`, `op.exe`, `ssh.exe`, `powershell.exe`) does not start in a build, or git asks for a user name | WSL's way to start Windows programs does not work there. Fetch what is private before the run (`swift package resolve`, `git fetch`), or use a credential helper or an SSH key of the distribution's own. |
| `Bad system call` (status 159, signal 31) | A 32-bit program. Use a 64-bit one of the distribution's architecture. |
| `cannot close the sockets of Windows to … (seccomp: …), so it is not started` | WSL 1, or an xless that another architecture's emulator runs: neither has the filter. `wsl --set-version <distribution> 2`, and the xless (or image) of your processor. |
| `note: Windows is in reach` (or `may be in reach`) `of the project's code here …` | [A distribution for builds](security.md#a-distribution-for-builds): interop and automount off in `/etc/wsl.conf`, then `wsl --terminate <name>` in Windows. |
| `the secret store is unlocked, and in WSL with Windows in its reach …` | `xless lock`, and run it again: what is needed is asked after the build. (`unlock: { keep: never }` in config.yml has none kept.) Or the line above. |
| The passphrase is asked after the build, or `--no-input` is refused | The run unlocks nothing while the project's code runs there. For a run that nobody waits for: `xless run <dir> --to finalize` (an overlay: with `--build-number`), then `xless unlock`, then `xless run <dir> --from sign`. |
| `ended what the build left running: …` | That is meant: nothing of a build may run while the passphrase is asked. Start a daemon that you want to keep (a Metro server, a Gradle daemon) yourself, before the run. |
| `what the build left running cannot be ended, so nothing is signed or asked here` | Close the terminal (or `wsl --terminate <name>` in Windows), then `xless run <dir> --from sign` in another one. |

## `xless setup`

Natively (the default):

| Symptom | What to do |
|---|---|
| `a native setup needs python3, unzip, …, which are not on PATH` | Install them; the message prints the `apt-get install` line for Debian and Ubuntu ([native-install.md](native-install.md#what-it-needs)). |
| `the Swift toolchain does not run on this machine: …` | A library Swift's toolchain links against is missing (the cause names it). Install the packages the message lists, then run `xless setup` again (it downloads the toolchain again). |
| `… has sha256 …, not versions.env's …: nothing was installed` | The download is not the pinned file (cut short by a proxy, or changed upstream). Run `xless setup` again; if it persists, report it. |
| `… GB free under … for the native install (…)` | Free some space, or put the native install on a larger disk: `XLESS_NATIVE_HOME=/big/disk/xless-native xless setup …` (set it for `xless run` too). |
| `--arch … needs --docker` | A native setup installs for this machine's architecture only. Drop `--arch`, or add `--docker` to set up the xless image and the Xcode packs for those architectures. |
| `on a Mac xless builds with the Xcode that is installed, not with an exported SDK` (with a `.xip`, `--sdk` or `--reexport`) | Run `xless setup` with no source, or with `--xcode <Xcode.app>`. With `--docker` it takes the `.xip`. |
| `there is no pack for Xcode … (arm64) in …`, `xcode: "…" is pinned, but there is no pack …` when building (exit 2) | The store has no pack of that Xcode: `xless setup --xcode <that Xcode's .xip or .app>` adds one beside the others, or `xless setup --sdk <its export>`. With `--docker` the packs are elsewhere: `xless run --docker` prepares it from the export in the cache. |
| `the Darwin SDK of the pack … was prepared by another recipe than this xless uses` (or `the Swift Build of the pack …`, `the pack … has no Darwin SDK`, `the pack … is of pack format …`; exit 2) | The pack is stale: this xless prepares that part in another way ([maintainers.md](maintainers.md#xcode-packs)). The message names the command: `xless setup --sdk <the SDK export of that Xcode in the cache>` prepares it again; with no export, `xless setup --xcode <its .xip or .app>`. In a container the pack is read-only: run `xless setup --docker --sdk <that export>` on the host, then start the container again. |
| `the pack … has no Swift Build` (exit 2) | A native setup prepares no Swift Build part; only a pack prepared in xless's image has one. `xless setup --docker --sdk <the SDK export of that Xcode in the cache>` prepares it; then build with `xless run --docker`, or in a container of that image ([images.md](images.md#using-the-image-directly)). |
| `cannot tell whether the pack … is current: …` (exit 2) | xless's share lacks a file or a `versions.env` entry that the pack's recipe is made from: install xless again, or set `XLESS_SHARE` to its share directory. |
| `the pack … in … cannot be used: its pack.json cannot be read` | Remove the directory the message names and run `xless setup` again. |
| `XLESS_XCODE names …, a pack for …, which this … machine cannot use` (exit 2) | `XLESS_XCODE` names a pack of the other architecture: point it at a pack for this machine's, or unset it to use the store. |
| ``the store of Xcode packs … is on a file system that does not tell `Endian.h` from `endian.h`, and the SDK needs both`` | The SDK has headers whose names differ only in case. Set `XLESS_XCODES` to a directory on a case-sensitive file system (on a Mac a case-sensitive APFS volume), or build in Docker: `xless setup --docker` (its volumes are case-sensitive). With `--docker` (a setup, or a run that prepares a pack) it says to unset `XLESS_XCODES`, so that the packs are Docker volumes. Nothing was written. |
| `==> waiting for another xless setup, which is preparing the pack …` | Not an error: another setup prepares the same pack; this one goes on when it ends, and finds what it left. |
| `the overlay … needs, and this machine lacks: …` (exit 2) | A Tauri, Cargo or React Native overlay builds natively where its tools are, as in a kit's image; the message names what is missing (React Native needs Swift Build and the Xcode tool shims, which only the image has). Install the rest, or run it in Docker: `xless setup --docker --xcode … --with <kit>` once, then `xless run --docker --config …`. |
| `note: the Xcode that an older xless installed natively … is not used any more` | Not an error: a native install of before the packs. Setup prepares a pack instead; `xless clean --old` removes the old install. |

On a Mac, natively ([native-install.md](native-install.md#on-a-mac)):

| Symptom | What to do |
|---|---|
| `no Xcode on this Mac` | Install Xcode from the App Store (or a `.xip` from <https://developer.apple.com/download>) and open it once. The Command Line Tools alone have no iOS SDK. Without Xcode: `xless run --docker`. The account commands (`xless auth`, `provision`, `store`, `testflight`, `release` and so on) need none. |
| `Xcode … is not used: … is not signed by Apple`, `… is no program`, `it has no swift-build` | It was changed, or is no Xcode. Install it again, or choose another one with `DEVELOPER_DIR`. `… is not signed by Apple as <name>` of an Xcode straight from Apple: that Xcode names this program differently, and xless does not know it; please report it. |
| `Xcode … is not used: … can be written by other users`, `… belongs to another user` | Another user of the Mac could change it. `chmod go-w <that path>`, or give it to root or to yourself. Where the message names the access control list: `ls -led <that path>` shows it and `chmod -N <that path>` removes it. |
| `Xcode … is not used: the volume of … ignores who owns its files` | It is on a disk on which every user can write everything (Finder, Get Info: "Ignore ownership on this volume"). Turn that off, or move Xcode to `/Applications`. |
| `rcodesign, which signs, is not used from …: … can be written by other users` | Another user of the Mac could change the program that gets your signing key. `chmod go-w <that path>`, or set `XLESS_NATIVE_HOME` to a directory that only you can write. |
| `DEVELOPER_DIR=… is not in an Xcode` | Set it to `<Xcode.app>/Contents/Developer`, or unset it. |
| `xcode: "…" is pinned, but this Mac has …`, `… but DEVELOPER_DIR names …` | Install that Xcode next to the other (any name `/Applications/Xcode*.app`), change the pin, or build with `--docker`. |
| `Xcode … cannot build: …` | Open that Xcode once: it asks for its license and installs what is missing. |
| `XLESS_TOOLS has '…'` | `xcode`, `xless`, or one for each tool: `actool=xless,ibtool=xcode`. |
| `… loads @rpath/…, which the build did not make` (a `libswift…` library) | The app's lowest system needs a Swift library that only newer ones have. Raise `minimumOS` in xless.yml and the platform in Package.swift. |
| `Operation not permitted`, `EPERM` in an overlay's build | It wanted a file that the build's [sandbox](security.md#an-overlays-build-on-a-mac) does not open. A package or file of yours that the app needs: name it in `XLESS_BUILD_READ` (absolute paths, with `:` between them). Else build with `--docker`. |
| `unexpected return value from ssl handshake -9808` when cargo fetches a git dependency in an overlay's build on a Mac | cargo used libgit2, whose TLS asks the keychain's service, which the [sandbox](security.md#an-overlays-build-on-a-mac) refuses. xless sets `CARGO_NET_GIT_FETCH_WITH_CLI=true`, so cargo uses git: unset the `false` that you exported. A git dependency over SSH, or one that needs your credentials, is not fetched in the sandbox (it has neither your agent nor your keychain). |
| `… would open a home directory to the app's build code` | The overlay is right in your home directory, or the app's checkout is it. Keep the overlay in a directory of its own. |
| `… which is readable to the app's build code` | A secret's file is in the app's checkout, the overlay's directory or a path input. Keep it elsewhere, or in the store. |
| `rustup is not on PATH, and the app is written in Rust` | Install [rustup](https://rustup.rs), or build with `--docker`. |
| `XLESS_TOOLS asks for Xcode's actool or ibtool, which do not work in the sandbox …` | Unset it for overlays. |
| `xcodebuild failed: …` | The errors are above it, and the whole log is in the file that it names. |
| `xless.yml is not what it was when this run began, so nothing is signed` | The build changed xless.yml, or you did meanwhile. Look at it (`git diff`), then run again, or `--from sign`. |

With `--docker`:

| Symptom | What to do |
|---|---|
| `DOCKER_CONTEXT is … (set in …), but docker has no context of that name; its contexts: …` (exit 2, before anything runs; `xless run` and the scripts too) | `DOCKER_CONTEXT`, in the environment or in the file the message names (`testflight.env`), names a context docker does not have. Set it to one that `docker context ls` lists, or remove it: xless then uses docker's current one when `DOCKER_HOST` is set, else `colima-xless` when that context exists, else docker's current one ([images.md](images.md#which-docker)). |
| `docker is not installed (or not on PATH)`, or `` `docker info` failed `` | Check that `docker info` works in your shell. If Docker is missing, install Docker Engine with the buildx plugin: <https://docs.docker.com/engine/install/>. |
| `Docker refused the connection: permission denied on its socket` | Add yourself to the `docker` group: `sudo usermod -aG docker $USER`, then log out and in again (or run `newgrp docker`). |
| `cannot connect to the Docker daemon` | Start Docker: `sudo systemctl start docker`. |
| `docker buildx is not available` | Install Docker's buildx plugin (the `docker-buildx-plugin` package on Docker's own apt and dnf repositories). |
| `… GB free under … for the cache (the SDK export, …)` | Free some space, or put the cache on a larger disk: `XDG_CACHE_HOME=/big/disk/cache xless setup …`. See the disk check below. |
| `… GB free under … for Docker's data root (…)` | Free some space (`docker system prune`), or move Docker's data root to a larger disk. See the disk check below. |
| `… is not a supported Xcode (supported: Xcode 26.0.1 (17A400), Xcode 26.1 (17B55), Xcode 26.1.1 (17B100), Xcode 26.2 (17C52), Xcode 26.3 (17C529), Xcode 26.4 (17E192), Xcode 26.4.1 (17E202), Xcode 26.5 (17F42), Xcode 26.6 (17F113), Xcode 27.0 (27A266a), Xcode 27.1 (27A9275), Xcode 27.2 (27B52))` | The file is not one of the supported downloads: another Xcode version, a beta, or an incomplete download. Download a supported one ([apple-requirements.md](apple-requirements.md#how-to-get-xcode-on-linux)). |
| `… contains ':', which docker cannot mount` | Move or rename the `.xip` so that its path has no `:`. |
| Setup was interrupted | Run the same command again. A half-written SDK export or download is deleted, never reused; installed tools and images already built are kept. A pack is prepared beside its place and put there whole, so the pack that was there stays as it was. |
| `the pack … is used by a running container: …; preparing it now would replace it under it` | A run uses the pack that this setup would prepare again. Wait for it to end, or stop it with the `docker stop` the message names, then run setup again. |
| `the pack … is current for this xless: nothing to prepare` | Not an error: the pack is there, and its recipe hashes are this xless's. `--reexport` exports the SDK again from the Xcode. |
| `note: … image tags of an older xless (as …) are not used any more` | Not an error: the per-Xcode images and the tools image of older releases, or those of xless 0.10 and older, which nothing uses any more. `xless clean --old` asks, and removes them. |
| `this xless is a development build … there is no release to download the linux-<arch> xless from` | Only with `--arch` for the other architecture and an xless built from source: set `XLESS_BIN_ARM64` or `XLESS_BIN_AMD64` to a Linux `xless` binary of that architecture. |

### The disk check

Before it runs anything, `xless setup` checks the free space in two places, per architecture it builds (`--arch`;
natively, this machine's only):

| Where | Asked for | Why | Set by |
|---|---|---|---|
| The cache: `$XDG_CACHE_HOME/xless`, else `~/.cache/xless` | 17 GB, only when this run exports the SDK | xtool unpacks the `.xip` into the SDK export there (measured peak about 15 GB); about 3.5 GB stays | `XLESS_SETUP_CACHE_GB` |
| The store of Xcode packs: `$XLESS_XCODES`, else `~/.local/share/xless-native/xcodes` (native only) | 10 GB, only when this run prepares a pack | the pack's Swift toolchain (about 4 GB unpacked, from a 1.1 GB download) and its installed SDK (about 3.5 GB) | `XLESS_SETUP_NATIVE_GB` |
| Docker's data root (`docker info`, `/var/lib/docker` by default; checked on Linux, with `--docker` only) | 30 GB | the image, its kits and their build cache, and the pack volume (the image is about 6.5 GB, a pack 6.7 to 7.3 GB) | `XLESS_SETUP_DOCKER_GB` |

The figures are decimal GB (10^9 bytes), from `versions.env`, measured on first runs from the Xcode 26.2, 26.6 and 27.0
`.xip`s (the native ones: [acceptance-m5.md](acceptance-m5.md)). With `--arch arm64 --arch amd64` each is doubled. The refusal names the
directory it checked, the free and the needed space, and the variable. If you know a run needs less, for example
because most image layers are already built, set that variable to the GB per architecture to ask for:
`XLESS_SETUP_DOCKER_GB=10 xless setup …`. `xless setup --dry-run` prints what the check asks for.

After an upgrade of xless, the packs are used as they are, unless the new xless prepares a part of them in another way:
then `xless setup` (or, with `--docker`, the next run) prepares that part again from the SDK export. The new xless has an
image of its own, `xless:<version>-<arch>`, which `xless setup --docker` builds; the previous version's stays on disk
until `xless clean --old` removes it.

`xless setup --reexport` exports the SDK again even when the cache has it. The cache is
`$XDG_CACHE_HOME/xless`, else `~/.cache/xless`; deleting it costs only a new export.

### Without the .xip

The `.xip` is needed only to export the SDK. Once an export exists, `xless setup` (native or `--docker`) can run
from it instead, for example on a CI runner that kept `~/.cache/xless` but lost its packs:

- `xless setup --docker` with neither `--xcode` nor `--sdk` reuses the export in `~/.cache/xless/sdk/` when exactly
  one export there, of a supported Xcode, holds every architecture the run sets up.
- `xless setup --docker --sdk <dir>` names the export: the directory that holds `<arch>/darwin.xtoolsdk` and
  `toolchain-meta.json`, such as `~/.cache/xless/sdk/xcode27.0-27A266a`, which may be anywhere.

The Xcode is read from the export's `toolchain-meta.json` (or, without one, from its `xcode<version>-<build>` name)
and must be one `versions.env` supports. Nothing is exported, so the disk check skips the cache.

| Symptom | What to do |
|---|---|
| `no --xcode, and no SDK export under … to reuse` | Nothing to reuse: pass the Xcode, `xless setup --xcode <Xcode.xip>`. |
| `… holds 2 SDK exports for …` | Pick one with `--sdk <dir>`, or pass `--xcode`. |
| `no SDK export under … holds amd64 …`, or `the SDK export … holds no amd64 SDK` | The export has no SDK for that architecture: pass `--xcode` to export it, or drop that `--arch`. |
| `… holds no SDK export (<arch>/darwin.xtoolsdk)` | `--sdk` takes the export itself, not its `<arch>` directory or the `darwin.xtoolsdk` inside it. |
| `… is an SDK export of Xcode build …, not a supported Xcode` | That Xcode is no longer supported: set up a supported one with `--xcode`. |
| `--reexport exports the SDK again, which needs the Xcode` | Add `--xcode <Xcode.xip>`. |

## Building

| Symptom | What to do |
|---|---|
| `the image xless:<version>-<arch> is missing (xless images are never pulled from a registry)` (exit 2) | A run never builds the xless image: `xless setup --docker` does, and needs no Xcode for it. With `--arch` for another architecture: `xless setup --docker --arch <arch>`. |
| `there is no xless image on this machine …, and xless:local-… is an older xless's, which is not used` (exit 2) | The images of an older release are not used any more ([images.md](images.md#from-older-layouts)): `xless setup --docker` builds the new one, and the pack from the SDK export in the cache when there is one (else `--sdk <export>`). |
| `… pins xcode: "…", but there is no pack of Xcode … for … in …, and there is no SDK export … to prepare it from` (exit 2) | The run would prepare the pack from the export, and there is none: `xless setup --docker --xcode <that Xcode's .xip or Xcode.app>`. |
| `==> preparing the pack … of Xcode … first (…)` | Not an error: the pack is missing or a part of it is stale, and the SDK export is in the cache, so the run prepares it before it builds ([images.md](images.md#what-a-run-does)): on an arm64 Mac a whole pack took 6 min 24 s (Xcode 26.2) and 6 min 55 s (27.0), the `sdk` part of the 26.2 pack alone 1 min 33 s, and 2 min 43 s in an earlier run. |
| `… is for amd64, not arm64`, `… is the image of xless …, not of …` (exit 2) | The image is another architecture's or another xless's: run `xless setup --docker` again. |
| `the volume xless-xcode-…, which a container of this run would mount writable …` (exit 2) | No container of a run may write a pack. Name another volume (for `XLESS_RN_WORK_VOLUME`, one that does not start with `xless-xcode-`). |
| `XLESS_XCODES (…), the store of the Xcode packs, and …, which a container of this run would mount writable …, overlap` (exit 2) | The store is in the project, the overlay's source or a cache the build writes, or holds one of them. Set `XLESS_XCODES` to a directory apart from them. |
| `XLESS_IMAGE names …`, `image: in … names …` (exit 2) | An [image of your own](images.md#an-image-of-your-own) that is missing, is built for another architecture, on another xless's image or an earlier build of this one's, or is not built on one at all. The message has the `docker build` that fixes it. |
| `==> note: XLESS_SIGN_IMAGE is set, but nothing reads it any more` | Not an error: the steps with the secrets run in the xless image. Unset the variable. |
| `warning: …/xless.yml is not what it was when this run began` | Something changed it meanwhile: you, or the build's code. The run signed by what it was; look at the change (`git diff`) before the next run ([security.md](security.md#the-build-and-your-secrets)). |
| `… was not built (docker build exited with code …)` | The kit's build failed; its output is above the line. It needs buildx (`docker buildx version`), the network and room on Docker's disk. |
| `==> building the image xless:<version>-<arch>-tauri` (or `-react-native`) | Not an error: a kit an app needs is built once, when it is missing or older than xless ([images.md](images.md#what-there-is)). It needs the network. |
| `testflight: set ASC_KEY_ID in the environment or …` (exit 2) | The run includes `sign`. Set up the secrets ([signing-and-testflight.md](signing-and-testflight.md#one-command-testflight)), or stop before signing with `--to finalize`. |
| `testflight: the work copy … is in use by another run (pid …)` (exit 2) | Another `xless run` is building the same project or overlay ([one run per work copy](signing-and-testflight.md#one-command-testflight)). Wait for it to end, or stop it with the `kill` the message names. Its containers are removed when it stops. |
| `testflight: the work copy … may be in use by another run (pid …)` (exit 2) | A run that was killed, or one on another machine or in another container: which, this one cannot tell. The message says why, and what to do once no run works there any more. Do it in that order: the lock is the only place that says where a killed run's secrets are. |
| `==> work copy …: the run that held it (pid …) is gone without cleaning up` | Not an error: an earlier run was killed with SIGKILL (a CI runner's timeout, the OOM killer, `kill -9`). This run stops what it left, its containers or its xless, then builds. |
| `testflight: the step of the run that held the work copy … does not stop` (exit 2) | The killed run's xless ignored SIGTERM for 5 seconds. Stop it with the `kill -9` the message names, then run again. |
| `testflight: could not remove the secrets that the run that held the work copy … left in …` (exit 2) | Something in that directory cannot be deleted. Remove it with the `rm -rf` the message names, then run again: the lock does not name it any more. |
| `==> note: …, where it may have left secrets, is not removed` | The killed run's lock names a directory that is not as a run makes it, that others may use too, or whose path leads elsewhere by now. Look at it, and remove it yourself if it holds that run's secrets: the lock does not name it any more. |
| `==> note: secrets that it may have left are not removed: look for …` | The run was killed while it wrote its secrets, and the file that says where they are is gone (a restart empties /tmp). The message says where they are made. |
| `… /xless.yml not found (is '…' an xless project?)` | `xless run` takes the project directory, the one holding `xless.yml`; overlay apps take `--config <overlay.yml>`. |
| `could not read Username for 'https://…'`, `Host key verification failed`, `Permission denied (publickey)` from git, ssh, npm, cargo, swift or pod, which ask you when you run them yourself | The tools xless runs have no terminal to ask on ([security.md](security.md#who-may-use-what-the-agent-holds)), so they fail at once. Give the answer beforehand: `ssh-add` for a key with a passphrase, `ssh <host>` once to accept its key, `git config credential.helper …` or a token for `https://`, or fetch once by hand (`git ls-remote`, `pod install`). |
| `rm: … Permission denied` in a project you built with `--docker` | The build container runs as root, so the files it creates in the project (`.xless`, `.build`, `.bsp`, `xtool`, `xtool.yml`) belong to root. `sudo rm -rf .xless .build .bsp xtool xtool.yml`, or hand them back: `docker run --rm -v "$PWD":/work -w /work alpine chown -R "$(id -u):$(id -g)" .xless .build .bsp xtool xtool.yml`. |

## App Store Connect

`xless upload` maps App Store Connect errors to explanations; unknown codes are printed verbatim. Network calls retry
only on HTTP 5xx, 429 and transport errors (at most 5 attempts); nothing else is retried. A create is sent again only
after a wait and a reading that shows nothing was made (a TestFlight group or a profile, of which Apple may make two, once at
most after an unclear answer), and one that could not be found again (a certificate, a key, an invitation) never is.

| Symptom | Meaning and fix |
|---|---|
| 90725 | The SDK version in a binary's `LC_BUILD_VERSION` was not patched. This is an xless bug; report it with `xless inspect` output. |
| 90189, 90062, "bundle version must be higher", "Redundant Binary" | This build number was already uploaded, or is not higher than an earlier upload of this version (from any machine). Use a higher one (`--build-number` / `XLESS_BUILD_NUMBER`, see [build numbers](signing-and-testflight.md#build-numbers)) or bump `version`. |
| 90717 | An app icon has an alpha channel. Re-export it without transparency. |
| 90022, 90023, 90713, 90704 | App icon problem. See [known gaps](research/parity-known-gaps.md). |
| App Store Connect shows a grey grid placeholder instead of the app's icon | The App Store version being prepared has no build attached; the icon shows once it has one. A build attaches only to a version of its own version string: `xless release create <version>` gives the version being prepared the build's version string, and `xless release attach <version>+<build>` attaches the build ([release.md](release.md)). The build is not broken: for a single-size PNG icon, `GET /v1/builds/{id}/icons` returns Apple's `Placeholder.mill` as the `masked: true` icon and the build's `iconAssetToken` is 152 x 152 for an Xcode build too ([what was measured](research/parity-known-gaps.md#not-the-cause-of-the-placeholder-icon)). |
| 90135 | A binary carries a secure timestamp. App Store signing must use no timestamp server. This is an xless bug if you see it. |
| 90562 | `Assets.car` is invalid. Retry without `assets:` to isolate it, and report it as an xless bug (AssetKit is vendored in `ThirdParty/AssetKit`). A maintainer can check the file with `xcrun assetutil --validate-file Assets.car` on a Mac (`make parity` does this). See [known gaps](research/parity-known-gaps.md). |
| 90534, 90111, "Invalid Toolchain" | App Store Connect rejected the toolchain metadata. Report it with `xless inspect` output; a maintainer compares it with an Xcode build using `make parity`. |
| 90683 | A usage-description string (`NS…UsageDescription`) is missing. Add it via `infoPlist` in `xless.yml`. |
| 91053, "privacy manifest" | The privacy manifest lacks a required-reason API declaration. Update `PrivacyInfo.xcprivacy`. |
| 90208, "MinimumOSVersion" | Info.plist `MinimumOSVersion` disagrees with the binary. Align the `platforms` in `Package.swift` with `xless.yml`. |

Other things worth knowing:

- Apple's upload requirements (checked 2026-10-13): built with SDK 26 or later; iOS minimum OS 13.0 or later.
  `finalize` refuses older SDKs.
- Loose `.dylib` files are rejected at `finalize`; xless does not wrap them as frameworks.
- `finalize` refuses a Mach-O image whose LINKEDIT tables `dyld` would reject as misaligned (the app would crash at
  launch); `xless inspect` lists them per binary (`linkeditProblems`).
- The App Store Connect API cannot create the app record: `xless apps create` does it through the Apple ID web session
  (undocumented, so it may break when Apple changes its pages), or create it by hand after the bundle ID is registered
  ([bootstrap.md](bootstrap.md#5e-app-record)).

## Apple account commands

Errors read `[account] cause — fix` and exit with code **20** ([apple-account.md](apple-account.md#errors) maps App
Store Connect's 401, 403, 404, 409 and 429 to their fixes). `xless release submit` exits **21** when its pre-flight
found problems and **22** when the version is already in review; nothing was sent in either case. `xless secrets`
reports its own errors as `[config]`, exit 10.

| Symptom | What to do |
|---|---|
| `xless release submit`: `… PPM.compliance.form.SECURITYASF395E …`, `… AIGENERATEFD1DE …` | Since November 2026 a new app sold in China mainland cannot be submitted until its Security Assessment and AI-Generated or Synthetic Content declarations are answered. They have no App Store Connect API: answer them in App Store Connect (the app → General → App Compliance), or list `availability.territories` without `CHN` and run `xless store push`. Then run `xless release submit` again. |
| `missing secret ASC_KEY_ID — set ASC_KEY_ID or ASC_KEY_ID_FILE, or keep the API key in the secret store …` | No API key resolves: create one (`xless auth api-key create`), import yours (`xless auth api-key import`), or set the variables. `xless auth status` shows what resolves, from where, without reading a secret. |
| `there is no secret store at …` (exit 10) | `xless secrets init` first ([secrets.md](secrets.md)). |
| `the secret store is locked and there is no terminal to ask its passphrase on` | The command runs without a terminal (a script, `nohup`, CI). Run it in a terminal, or run `xless unlock` first in the terminal the script is started from. A cron job or a service is not served by an unlock: it, like CI, uses `NAME` / `NAME_FILE` variables instead of the store. |
| `[input] --no-input (XLESS_NO_INPUT): xless would ask for …` (exit 23) | The command needed something typed, and `--no-input` is set: the fix says what to hold beforehand (`xless unlock`, `xless auth login --keep`) or which option answers it (`--yes`). `xless auth status --json` shows what is held and until when ([apple-account.md](apple-account.md#xless-auth)). |
| `xless unlock` was run, and a command still asks the passphrase | It ended: after its time, 2 hours without use, sleep, or (macOS) a locked screen (`xless auth status`); or the command runs in another terminal (run `xless unlock` there too), or in no terminal at all (cron, a service, `ssh host xless …`). Tools that xless runs are refused on purpose ([security.md](security.md#who-may-use-what-the-agent-holds)). |
| Every command asks whether to keep what was typed | `unlock: { keep: never }` or `{ keep: always }` in config.yml answers it once and for all ([secrets.md](secrets.md#staying-unlocked)). |
| A script of xless commands asks the passphrase again and again | `xless session -- ./script.sh` asks once for all of it ([one unlock for a script](secrets.md#one-unlock-for-a-script)). Inside it, a command run by another tool in a session of its own (`setsid`, a service), or with a cleared environment, is not served. |
| `install.sh: this runs as root, and … is another user's` | `curl … \| sudo sh` on a Mac keeps your HOME, so root's files would be in your `~/.local`. Run the line without `sudo`, or set `XLESS_PREFIX` to install for everybody. |
| `this xless has no code signature …` | The agent compares programs by their code signature, so it takes no unsigned one: no package of a release is, nor what `swift build` makes of this repository (`Package.swift` has the linker sign it, which for Intel it does not by itself). Another build, or a program whose signature was taken off, gets one with the command in the message: `codesign --sign - <path of xless>`. |
| `macOS does not say which program xless is …` | Its file was changed after it was signed (install or build it again), or xless runs in a sandbox that hides processes (run it outside). |
| `the xless agent that holds your unlock was started by another xless …` | xless was upgraded, or two installs are in use (each version speaks its own protocol): `xless lock`, then `xless unlock`. |
| `an xless agent (process …) does not answer …` | That agent is stopped or hangs (or something else listens in the agents' directory): nothing is taken from it, and nothing dropped. `kill -9 <process>`, then `xless lock`. |
| `… xless-agent … is not a directory`, `belongs to another user`, `can be used by others` | Something else is where the agent's sockets go, so xless neither makes nor uses an agent there. Look at it, then remove it. |
| `the store cannot be kept unlocked here: …` | No agent can run here (xless was started without a shell, as by `ssh host xless …`, or Linux is older than 5.3) and there is no kernel keyring: each command asks. Run it from a shell (`ssh -t host`, `docker exec -it … bash`). |
| `there is no session bus to reach the Secret Service …`, `nothing on the session bus provides the Secret Service …` | `secrets.backend` is `secret-service`, and there is no desktop session here (ssh, a container, WSL) or no keyring runs in it. Run xless in your desktop session, or set `secrets: { backend: vault }` ([secrets.md](secrets.md#keeping-the-secrets-in-your-desktop-keyring-the-secret-service)). |
| `--no-input …: xless would ask for the keyring's window …`, `… is locked, and there is no display …` (exit 23) | The keyring is locked, and its window could not be shown. Unlock it first (log in to the desktop, or in Seahorse or KWallet Manager), then run again. |
| `the Secret Service does not offer the encrypted session …` | The keyring offers secrets in clear on the bus only. Allow that with `allow-plain: true` under `secrets:`, or keep the secrets in the vault. |
| `the secret store has several entries for ASC_KEY_P8: …` | Pick the team: `--team <TEAM_ID>`, or `xless team use <TEAM_ID>`; entries of a team are named `NAME@<TEAM_ID>` or recorded with `--team-id`. |
| `… is accessible to other users`, `… is a symlink`, `… belongs to another user` | xless refuses a store others could read or swap, and never fixes it: `chmod 700 ~/.local/share/xless/vault`, `chmod 600` the files in it, or move the symlink away. |
| `the secret store was written by a newer xless …`, `the entry … was written by a newer xless` | A newer xless changed the store: this one reads the entries it knows but changes nothing. Upgrade xless (`xless upgrade`, or the install line again: [install.md](install.md#upgrade)) ([secrets.md](secrets.md#store-format-and-older-xless-releases)). |
| `the secret store failed its integrity check` | The file, or one entry, was altered or damaged: nothing was read from it. Restore it from a backup, or remove it and import the keys again ([security.md](security.md#wiping-everything)). |
| `signing in to Apple needs an interactive terminal` | A web-session command ran without a terminal. Run it in one, or keep a session first in this terminal: `xless auth login --keep`. |
| `… old two-step verification …` | xless supports two-factor codes and security keys only; use an Apple ID with two-factor authentication (another Admin of the team) or the [browser way](bootstrap.md#appendix-the-same-in-a-browser). |
| `… security key …` (none connected, `permission denied`, not registered, busy with another program, unplugged, not touched in time, PIN) | See [Signing in with a security key](apple-account.md#signing-in-with-a-security-key). Over SSH or on a server, `/dev/hidraw*` usually needs the udev rule shown there. |
| `Apple has agreements or terms pending for this account …` | xless never accepts legal terms. The Account Holder accepts them on the page the error names (App Store Connect > Business, or developer.apple.com/account), then run the command again. |
| `the Apple ID session cannot be kept here` | As for the store, above: run without `--keep`, or from a shell. |
| `the Apple ID session is saved across reboots in xless's encrypted store only` | `--across-reboots` does not work with a credential helper, the macOS Keychain, Windows' own key or the Secret Service ([why](security.md#across-reboots)): leave it out. |
| A web-session command fails with `App Store Connect answered HTTP …` or `the developer portal …` | These interfaces are undocumented and may have changed. The error names the page to do it in a browser meanwhile; please report it with the `--verbose` trace (it is redacted: [security.md](security.md#process-hardening)). |
| Apple refuses a kept session before its time | Apple ended it. The command asks for the password (and a code, if Apple wants one) and keeps the new session for the rest of the time; without a terminal, run `xless auth login --keep` in one. |
| `HTTP 403` from the App Store Connect API | The key's role is too narrow: the fix names the role and `xless auth api-key create --role <ROLE>`. |
| `API key <ID> was created, but xless does not have its private key` | Apple serves a new key's private key once, and the download or the store failed. Revoke that key (`xless auth api-key revoke <ID>`, or `xless keys revoke <ID>` for an auth key) and create another. |

## Known gaps

- `Assets.car` matches actool's for a single-size app icon since xless 0.13.2, which writes its MultiSized Image
  renditions; transparent images and colorsets match too (`Opaque`, colour space, scale). What still differs is in
  [research/parity-known-gaps.md](research/parity-known-gaps.md). None of it is why App Store Connect shows a
  placeholder icon: see [App Store Connect](#app-store-connect).
- Single-size app icon sets with dark or tinted variants are not handled. xless falls back to AssetKit's output, and
  the resulting `CFBundleIcons` may be malformed (not verified against App Store Connect). Use a plain single 1024px
  icon.
- App Store Connect took the builds of a small `xless.yml` app without the MultiSized Image renditions for TestFlight
  ([acceptance-m7.md](acceptance-m7.md#record)), and a build with them (xless 0.13.2, 2026-11-30, as reported from a
  real account). With dark or tinted variants it was not tried, and App Review has seen neither
  ([#181](https://github.com/fmsouza/xless/issues/181)).
- Apple documents a per-team limit only for Developer ID Application certificates (five), which `sign bootstrap` and
  `xless certs create` check; for other types App Store Connect refuses one too many itself
  ([bootstrap.md](bootstrap.md#how-sign-bootstrap-behaves)).
- App Store Connect upload API notes: [research/asc-build-uploads.md](research/asc-build-uploads.md).
- The amd64 images have run under Rosetta on an Apple-silicon Mac, not yet on a native x86_64 host
  ([acceptance-m4.md](acceptance-m4.md)).
