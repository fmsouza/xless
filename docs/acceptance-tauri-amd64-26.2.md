# HelloTauri on amd64 and on Xcode 26.2 — acceptance

Scope: [issue #21](https://github.com/fmsouza/xless/issues/21). HelloTauri has been checked against a Mac reference only
on arm64 with Xcode 27.0 ([acceptance-m5.md](acceptance-m5.md)). This is a **checklist for the maintainer**, not yet
run: it needs Xcode `.xip` downloads, a Mac with Xcode 26.2 and an amd64 Docker, which the change that wrote it did not
have. What that change could test without them: `Tests/shell/test-tauri-linux.test.sh` (the script's architecture, pack,
overlay and reference choices, and every refusal, with a fake docker) and `swift test` (the 26.2 overlay is the example
overlay pinned to 26.2, nothing else). Fill in the result column as you go.

| # | Criterion | Result (exit, time, disk) |
|---|---|---|
| 1 | amd64, Xcode 27.0: `scripts/test-tauri-linux.sh`, iOS | |
| 2 | amd64, Xcode 27.0: `scripts/test-tauri-linux.sh --platform macos` | |
| 3 | amd64 against arm64, Xcode 27.0: `scripts/arch-compare.sh`, iOS and macOS | |
| 4 | Xcode 26.2 Mac reference recorded and committed, iOS and macOS | |
| 5 | Xcode 26.2 on Linux, against that reference, iOS | |
| 6 | Xcode 26.2 on Linux, against that reference, `--platform macos` | |

## Before you start

- [ ] An ordinary clone of xless (**not a `git worktree`**: the work copy is synced with git in the read-only `/repo`
  mount, and a worktree's `.git` file points outside it), checked out at the release's tag:
  `git clone https://github.com/fmsouza/xless && cd xless && git checkout v<version>`.
- [ ] After `xless setup` (below), `docker image ls xless` lists `xless:<version>-<arch>-tauri`. In a checkout the
  scripts default to the commit's tag, which a release's setup does not build, so:
  `export XLESS_IMAGE=xless:<version>-<arch>-tauri`.

How the script takes another architecture, Xcode, overlay and reference: [tauri.md](tauri.md#linux-parity-test). A pin
mismatch (the overlay's `xcode:` is not `XLESS_XCODE_PIN`) is refused by `prepare`. The example overlay with a 26.2 pack
fails against the 27.0 reference on the SDK-identity keys; that is expected, which is why the 26.2 run takes the 26.2
overlay and reference together.

## A. amd64, Xcode 27.0

On a native x86_64 Linux host with Docker (best in the same session as #16), or under Rosetta on an Apple-silicon Mac
with `ARCH=amd64` before each script.

- [ ] `xless setup --docker --xcode ~/Downloads/Xcode_27.xip --with tauri` (add `--arch amd64` on an arm64 Mac).
- [ ] `scripts/test-tauri-linux.sh` exits 0 and prints `HelloTauri matches the Mac reference`.
- [ ] `scripts/test-tauri-linux.sh --platform macos` exits 0 and prints `HelloTauri macOS matches the Mac reference`.
- [ ] Copy the finalized apps out of the work volume, for `<p>` = `ios`, then `macos`:

  ```sh
  mkdir -p ~/hellotauri-amd64/<p>
  docker run --rm -v xless-work:/w:ro "$(sed -n 's/^ALPINE_IMAGE=//p' versions.env)" \
    tar -C /w/xless.overlay.example/.xless/build/<p>/final -cf - HelloTauri.app | tar -C ~/hellotauri-amd64/<p> -xf -
  ```

  Under Rosetta on an arm64 Mac the volume is `xless-work-amd64`. Do the same for the arm64 builds of the same commit on
  an arm64 host, into `~/hellotauri-arm64/<p>`.
- [ ] `scripts/arch-compare.sh ~/hellotauri-arm64/ios/HelloTauri.app ~/hellotauri-amd64/ios/HelloTauri.app` exits 0, and
  so does the same for `macos`.

## B. Mac reference, Xcode 26.2

On a Mac with Xcode 26.2 (17C52).

- [ ] `DEVELOPER_DIR=/Applications/Xcode_26.2.app/Contents/Developer make tauri-reference APP=samples/HelloTauri OUT=samples/HelloTauri/reference-26.2`
- [ ] `DEVELOPER_DIR=/Applications/Xcode_26.2.app/Contents/Developer make tauri-reference APP=samples/HelloTauri PLATFORM=macos OUT=samples/HelloTauri/reference-26.2/macos`
- [ ] Copy `samples/HelloTauri/reference/allowed-gaps.txt` to `reference-26.2/` and
  `samples/HelloTauri/reference/macos/allowed-gaps.txt` to `reference-26.2/macos/`, and review each against the new
  reference ([research/parity-known-gaps.md](research/parity-known-gaps.md#tauri-ios)). The script refuses a reference
  without them.
- [ ] `git add samples/HelloTauri/reference-26.2`: the `.gitignore` keeps the recorder's logs out; check that only
  `reference.json`, `calls.json`, `dmg.json` and `allowed-gaps.txt` are staged.

## C. Linux, Xcode 26.2

- [ ] `xless setup --docker --xcode ~/Downloads/Xcode_26.2_Universal.xip --with tauri`
- [ ] iOS, then the same with `--platform macos`; each exits 0. On a Mac host the iOS run also compares the asset catalogs.

  ```sh
  XLESS_XCODE_PIN=26.2 XLESS_TAURI_OVERLAY=samples/HelloTauri/xless.overlay-26.2.yml \
    XLESS_TAURI_REFERENCE=samples/HelloTauri/reference-26.2 scripts/test-tauri-linux.sh
  ```

## D. Record

- [ ] Fill in the table above: exit code, time, and the disk used.
- [ ] Fix any difference, or list it in `reference-26.2/allowed-gaps.txt` (or `reference-26.2/macos/allowed-gaps.txt`)
  with its reason, and in [research/parity-known-gaps.md](research/parity-known-gaps.md#tauri-ios).
- [ ] Drop the "not yet recorded" notes from [tauri.md](tauri.md#linux-parity-test),
  [research/parity-known-gaps.md](research/parity-known-gaps.md#tauri-ios) and [react-native.md](react-native.md).
- [ ] Close #21 from that pull request. The 26.2 HelloTauri build is also an input of #22's step 2.
