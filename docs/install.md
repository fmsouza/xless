# Install: upgrades, versions, checking a download

The install lines for each system are in the [README](../README.md#install). This page is about what they do and how to change
it. None of them needs an Apple account, Xcode or Docker: the account commands work right after the install, and what a build
needs is in [build.md](build.md).

## Linux and macOS

The line puts `xless` in `~/.local/bin` and its support files in `~/.local/share/xless`, on Linux (x86_64, arm64) and on
macOS 14 or later (Intel, Apple silicon). It checks the download against the release's checksums before it replaces
anything, and needs no `sudo`.

- **PATH.** If it says that `~/.local/bin` is not on `PATH` in this shell, run the `export` line it prints, and add that line to
  the file it names. On Linux, open a new terminal first: many systems add `~/.local/bin` at login once it exists.
- **Check it:** `xless --version`.
- **Upgrade:** `xless upgrade` ([below](#upgrade)); the line again does the same. Either replaces the program and its support files
  together, and keeps your secret store. xless refuses support files from another release than its own
  ([troubleshooting.md](troubleshooting.md#installing)).
- **A given release, or another place:** `XLESS_VERSION` and `XLESS_PREFIX`
  ([the line with both](troubleshooting.md#installing)).
- **The macOS program is signed ad hoc**, not by an Apple developer: [what that means](security.md#linux-and-macos). Install it
  with the line rather than from a browser's download.

## Windows

The line for Windows installs the account commands. What it needs, where things go, how to upgrade or remove it, and what is
not there: [native-install.md](native-install.md#windows). Builds run inside WSL 2, or on a Mac or Linux.

## Upgrade

```sh
xless upgrade --check            # installed and latest release; exit code 1 when a newer one is out, 0 when not (--json)
xless upgrade                    # shows from → to and the release notes, asks, and installs the latest
xless upgrade --version 1.4.0    # that release; the only way to an older one
```

It upgrades the install it runs from, found from its own path, as the install line would: the same release base
(`XLESS_RELEASE_BASE`), the same files and the same checks, and it keeps the same things (your secret store, `config.yml`, the
[native install](native-install.md)). It asks first (`--yes` answers; with `--no-input` and no `--yes` it stops, exit code 23).

- **Linux and macOS:** xless downloads the release's package and its own `install.sh`, checks both against the release's
  `SHA256SUMS`, and runs that `install.sh`, pinned to the release, for the prefix it runs from. That is the install line's
  replacement: the new program beside the old one, `share/xless` swapped (keeping `share/xless/vault`), the program renamed into
  place, and the previous `share/xless` put back on a failure or Ctrl-C.
- **Windows:** xless starts no program there, so it does the install line's steps itself, for `%LOCALAPPDATA%\Programs\xless`: the
  zip checked against `SHA256SUMS`, unpacked with the same checks, then the files swapped one by one (the running `xless.exe` is
  renamed aside, and an xless that runs meanwhile goes on), and put back on a failure. What it could not delete goes at the next start.
- **Provenance:** with [`gh`](https://cli.github.com/) installed and signed in, the package and `install.sh` are also checked with
  `gh attestation verify` (made by the release workflow of `fmsouza/xless`) before anything is replaced; one that does not check out
  stops the upgrade. Without `gh`, and on Windows, it says that they were not checked: the checksums were.
- **Afterwards:** it ends the [xless agent](secrets.md#staying-unlocked) of the old version, which the new one does not use (the next
  command asks the passphrase again), and links the release notes. The previous version's image and kits (with `--docker`) and an
  older native install stay: `xless clean --old` ([uninstall.md](uninstall.md#after-an-upgrade)).
- **An older release** only with `--version`. An older xless reads a store that a newer one changed but changes nothing in it
  ([secrets.md](secrets.md#store-format-and-older-xless-releases)).
- **What it refuses**, saying what to do instead: a build from source (`0.0.0-dev`: build the checkout again), a program whose
  `share/xless` is from another release, a prefix you cannot write, a program of another user (`sudo xless upgrade`), an install of
  Homebrew, Scoop or winget (upgrade it there), and on Windows an elevated terminal (`XLESS_ALLOW_ELEVATED=1` where there is no
  other) or an xless that is not in `%LOCALAPPDATA%\Programs\xless`. The install line works in each case.
- A release from before `xless upgrade` (its `SHA256SUMS` does not list `install.sh`) is installed with the line, which the error
  prints.

### A newer release

In a terminal, at most once a day, a line after a command says when a newer release is out:
`xless 1.5.0 is out (you have 1.4.0): xless upgrade`. To look, xless fetches the latest release's `SHA256SUMS` from the release
base in the background, once a day at most, with nothing about you or the machine in the request; the answer is kept in
`~/.cache/xless/update-check.json` (`$XDG_CACHE_HOME/xless`; on Windows xless's folder in `%LOCALAPPDATA%`). A command never waits
for it and never fails for it: offline, nothing is said. It is off in CI (`CI` and the like), with `--no-input`, without a terminal,
in a build from source, and when you turn it off:

```sh
export XLESS_NO_UPDATE_CHECK=1          # for this shell, or
echo 'update: { check: never }' >> ~/.config/xless/config.yml
```

## WSL 2

Inside a WSL 2 distribution, use the line for Linux, in the distribution's own shell. **Before you build there, read
[In WSL](security.md#in-wsl):** on a distribution as it is installed, a build can reach Windows, and be root in the
distribution, whatever xless does. [A distribution for builds](security.md#a-distribution-for-builds) says how to set one up
for that.

## Check a download

The installers check the release's checksum, and need no `gh` for it. Each release file (the tarballs, the Windows zip,
`SHA256SUMS`, `install.sh` and `install.ps1`) also carries a signed build provenance attestation: proof that the release
workflow of `fmsouza/xless` built it, from which commit. To check a file yourself with the
[GitHub CLI](https://cli.github.com/), signed in with `gh auth login`:

```sh
gh attestation verify xless-<version>-<linux|macos>-<arch>.tar.gz -R fmsouza/xless
```

## From source

[native-install.md](native-install.md#from-a-source-checkout) for a checkout on Linux; [CONTRIBUTING.md](../CONTRIBUTING.md) for
working on xless.

## Remove it

[uninstall.md](uninstall.md).
