# Dropping Docker mode for full native Linux builds: an evaluation (#209)

[#209](https://github.com/fmsouza/xless/issues/209) asks whether xless could stop building images and starting containers, and
build every app natively on Linux, as it does on a Mac. This page measures what Docker mode is today, what a bare Linux host
lacks, and what isolation would be lost, and answers the issue's four open questions with recommendations. Nothing here is
decided or planned: the follow-ups at the end are proposals with no issue yet.

## Recommendation

**Recommended: do not remove Docker mode now.** Full native Linux builds of Tauri, Cargo and React Native apps are worth having
in their own right (a Mac has them), and can go ahead without removing anything. Removing Docker mode should wait for a Linux
build sandbox that keeps the build away from the secrets as well as the build container does. Without that sandbox, removing
Docker takes away the documented way to build untrusted code on **every** system, the Mac included
([security.md](../security.md#an-overlays-build-on-a-mac): "When you do not trust an app's code, build it with `--docker`").

- **Secrets on Linux:** recommended, a sandbox in tiers (namespaces, else Landlock), and an overlay build refused where neither
  can be set, as on a Mac. The two-job pipeline, documented today for `xless.yml` apps only, would be documented for overlays too.
- **Supported Linux:** recommended, Ubuntu 22.04 and 24.04, arm64 and x86_64, as the tested set; Debian "known to work" once tried.
- **Swift Build natively:** recommended, compiled at setup, as a pack part already is today; not prebuilt.
- **How long Docker mode stays:** recommended, until every go criterion of [Stage 3](#a-staged-path) holds, then at least one
  release that warns and at least 8 weeks, before a breaking removal.

## What Docker mode is today

Measured at `d271a87` (`origin/main` on 2026-12-08) with `git ls-files` and `wc -l` ([Method](#method)). "Wholly" means the
file would go with Docker mode; "mixed" means only part of it would.

| Group | Files | Lines |
|---|---|---|
| Sources, wholly Docker: `Sources/XlessImages/*` (5 files, 608), `XlessRun/RunImages.swift` 125, `XlessRun/RunPack.swift` 344, `xless/HostDocker.swift` 58, `XlessCore/DockerContext.swift` 68, `XlessSDK/XlessRelease.swift` 63 | 10 | 1,266 |
| Sources, mostly Docker: `XlessSDK/SetupPlan.swift` 319, `XlessSDK/CleanPlan.swift` 131 | 2 | 450 |
| Sources, mixed: `SetupCommand` 738, `CleanCommand` 566, `ProjectRun` 491, `OverlayRun` 332, `RunSecrets` 358, `SetupDisk` 54, `DockerCommand` 109 | 7 | 2,648, of which 473 lines match `docker\|image\|container\|volume\|kit\|mount\|tmpfs` (case ignored: a rough measure of the Docker share, not a count of what would go) |
| Swift sources that mention "docker" | 71 of 479 | all Swift sources: 81,045 |
| Tests, wholly Docker: `XlessImagesTests` (4 files, 705), `HostDockerTests` 70, `DockerContextTests` 74, `RunDockerContextTests` 82, `RunImagesTests` 472, `RunPackTests` 327, `RunPackReachTests` 121; in `Tests/shell`: `docker-context` 82, `docker-images` 146, `fake-images` 62, `image-contents` 94, `image-direct` 104, `image-target` 27, `make-images` 30 | 17 | 2,396 |
| Tests, mixed: `SetupPlanTests` 447, `CleanPlanTests` 171; in `Tests/shell`: `clean` 620, `setup` 545 | 4 | 1,783 |
| Test files that mention "docker" (Swift and `Tests/shell`) | 73 of 418 | |
| Dockerfiles: `docker/Dockerfile` 162, `docker/tauri/Dockerfile` 35, `docker/react-native/Dockerfile` 106, `docker/Dockerfile.dockerignore` 15 | 4 | 318 |
| Scripts: `build-images.sh` 30, `docker-images.sh` 91, `docker-context.sh` 45, `test-rn-linux.sh` 244, `test-tauri-linux.sh` 110, `test-cargo-linux.sh` 164 | 6 | 684 |
| Docs: [images.md](../images.md) whole (374 lines, 71 of them name Docker), and Docker sections elsewhere. Lines that name Docker: `security.md` 50, `troubleshooting.md` 37, `maintainers.md` 35, `signing-and-testflight.md` 31, `react-native.md` 29, `uninstall.md` 22, `cargo.md` 20, `tauri.md` 16, `build.md` 16, `ci.md` 12 | 33 of 51 tracked pages | |

**Estimate** of what a removal would delete: about 2.2k to 2.8k source lines (about 3% of `Sources`), about 2.4k to 3.5k test
lines, the 318 Dockerfile lines, about 170 script lines (the three `test-*-linux.sh` would be rewritten to run natively, not
deleted), and most of `images.md`.

**Kept, because a native build needs them:** `docker/shims` (14 files: one-line wrappers around `xless shim …`, but for
`prepare/command`, a bare `command "$@"`, and the 25-line `xcodebuild`) and `docker/toolchain` (the inputs of
`scripts/fit-toolchain.sh`, which are in the `sdk` part's recipe hash, by path: `Sources/XlessCore/PackRecipe.swift:67-69`).
Moving `docker/toolchain` out of `docker/` changes every pack's recipe hash, so every pack prepared before would be stale and
prepared again. The shims are not in the hash.

**Disk.** On arm64 the image takes 6.5 GB and the kits 0.3 and 0.8 GB more; their build cache was not measured (`versions.env`,
the comment above `XLESS_SETUP_DOCKER_GB`). A pack volume takes 6.7 to 7.3 GB. A native setup needs a pack too, in its store
instead of a volume, so that part is not saved.

## What native Linux lacks

What builds natively today without `--docker` ([native-install.md](../native-install.md#what-it-builds),
`Sources/XlessRun/OverlayNeeds.swift:20-48`):

- **`xless.yml` projects** (Swift packages): everything, up to TestFlight; a macOS DMG needs the DMG tools on the host (below).
- **Cargo** where an Xcode pack and rustup are, and **Tauri** where Node is too: allowed, and neither runs Swift Build (the comment
  at `OverlayNeeds.swift:22-23` says neither runs the shims either, but tauri.md asks for the `xcrun` shim). On a host of your own both are **untested** ([cargo.md](../cargo.md#known-gaps), [tauri.md](../tauri.md)). A Tauri app
  also needs what the image adds: Node 24 with corepack, LLVM's binutils with `llvm-libtool-darwin`, and the `xcrun` shim first on
  `PATH`. `xless setup` installs none of these.
- **React Native**: refused on a bare host. It needs Swift Build, the Xcode tool shims (`XLESS_SHIM_DIR`), Node, Ruby, Bundler and
  `hermesc`, and a native setup prepares no Swift Build part.

| Need | In the image today | Native today | What native would take |
|---|---|---|---|
| Swift Build (`swbuild`) | a pack part, compiled by `scripts/pack-swift-build.sh` with the pack's toolchain | not prepared: `PackPlan.abilities` asks for `XLESS_SHIM_DIR` (`Sources/XlessSDK/PackPlan.swift:46-53`) | Point `XLESS_SHIM_DIR` at the release's shims. The host needs `libsqlite3-dev` and `libncurses-dev` (the script's header). The part's recipe hash names the distribution of `SWIFT_IMAGE` (`jammy`, `PackRecipe.swift:81-85`), which is wrong for a part compiled on another distribution. Naming the host's instead ends the rule that a pack prepared in the image is current on the host and the reverse (`docker/Dockerfile:135-136`). About 10 minutes per pack and architecture (`PackPlan.swift:30`). |
| Xcode tool shims | `/opt/xless/shims` (`docker/Dockerfile:134`); `PlistBuddy` moved to `/usr/libexec/PlistBuddy` (`:145`) | shipped in the release's share (`scripts/package-release.sh:107` copies `docker/`), unused by a native setup | Point `XLESS_SHIM_DIR` at the share. Build phases call `/usr/libexec/PlistBuddy` by its absolute path; Expo's dev-launcher phase guards every call, so a missing one silently leaves keys in the app ([react-native-ios-contract.md](react-native-ios-contract.md#script-phases-of-the-app-target-in-order), phases 6 and 9). Putting it there needs root or a mount namespace, and a native run would have to refuse when it is not xless's shim. |
| LLVM tools | jammy's `llvm` (14): `llvm-lipo-14` and `llvm-otool-14` linked without the suffix, `llvm-libtool-darwin`, `llvm-nm`; `llvm-strip` is the Swift toolchain's LLVM 21 `llvm-objcopy` at `/opt/xless/llvm/bin` (`docker/Dockerfile:114-123`) | the user's own | Find `llvm-<tool>-<N>` by its suffix. Take strip from the pack toolchain's `usr/bin/llvm-objcopy` (**inferred**: the image takes it from the Swift image, the same Swift release). The strip shim finds it beside the shim directory, or at `XLESS_LLVM_STRIP` (`Sources/xless/Commands/ShimCommands.swift:90-100`); the default would change. |
| DMG tools | `dmg` and `hfsplus` compiled from the pinned `LIBDMG_HFSPLUS_COMMIT`; `mkfs.hfsplus` from `hfsprogs` | the user's own: a missing one stops the DMG with "install libdmg-hfsplus and hfsprogs" (`Sources/XlessPackage/DmgBuilder.swift:134-137`). This holds for `xless.yml` macOS DMGs too. | Compile libdmg-hfsplus at setup into the native home (cmake, gcc, the zlib, bz2 and lzma headers, as the Dockerfile's `libdmg` stage does); `hfsprogs` from the distribution. Whether Debian still packages `hfsprogs` is **unverified**. |
| Node with corepack | both kits: Node 24.22.0, pinned by SHA-256 | the user's own | An optional pinned download (`NativeDownload` in `Sources/XlessSDK/NativeSetupPlan.swift` is that mechanism). |
| rustup-init | the `tauri` kit: 1.28.2, pinned | the user's rustup is accepted (`OverlayNeeds.swift:38-41`) | Nothing. |
| Ruby 3.4.8 and Bundler 2.7.2 | the `react-native` kit; Ruby compiled from source (jammy ships 3.0) | the user's own | Compile at setup, with `--with react-native` (build-essential and the libssl, libyaml, zlib and libffi headers). |
| hermesc | the `react-native` kit, compiled from `hermes-v250829098.0.16`; React Native's npm one is "macOS / x86_64" (`Sources/XlessCore/KitTools.swift:6-8`) | looked for at the fixed path `/usr/local/bin/hermesc` | Compile at setup into the native home (cmake, ninja, the libicu headers; how long it takes is **unmeasured**), and make the path configurable. |
| `SWIFT_DETERMINISTIC_HASHING=1` | the image's `ENV` (`docker/Dockerfile:73-77`); the `xcodebuild` shim sets it for a nested build | **set nowhere in `Sources`** | Without it Foundation's binary property lists (an Info.plist, `Expo.plist`) list their keys in another order on every run (the Dockerfile's comment). xless writes one itself too: `finalize` writes the app's Info.plist as a binary plist in its own process (`Sources/XlessFinalize/Finalizer.swift:55`). So setting it for the tools xless starts is not enough: xless needs it in its own environment, or must write the keys in a fixed order (**inferred** from the code, not measured). A native build on Linux has this gap today. |
| xtool, rcodesign | pinned | already installed natively (`NativeSetupPlan`) | Nothing. |

The `xless` binary itself is a static musl binary (`docker/Dockerfile:32-33`; the `package` job, `.github/workflows/pr.yml:186`),
so it runs on any distribution. What depends on the distribution is what would be compiled on the host (Swift Build, Ruby, hermesc,
libdmg-hfsplus), what is taken from it (LLVM's tools, `hfsprogs`), and the shared libraries the toolchain loads. Every pack's
toolchain is swift.org's Ubuntu 22.04 build ([native-install.md](../native-install.md#what-it-needs)).

## Keeping the secrets from the build

**Docker mode.** An overlay's build runs in a container of its own that gets no secret, with the source read-only; what it
leaves running ends with the container. Only the signing containers get secrets, in a tmpfs
([security.md](../security.md#the-build-and-your-secrets), [a build that means harm](../security.md#a-build-that-means-harm)).

**Natively on Linux.** Two `xless ship` processes. The build's has no secret variable, `XLESS_NO_SECRET_STORE=1`, a POSIX session
and an empty session keyring of its own, and xless is not dumpable (`Sources/XlessCore/ChildProcess.swift:4-24`). The build still
**runs as you and can read your files**. The seccomp filter (no vsock, no Windows sockets) applies in WSL only
(`ChildProcess.Filter.on(wsl:)`, `:62`), and so does ending what the build leaves running through a child subreaper
(`Sources/XlessRun/RunSecrets.swift:190`); both came with [#204](https://github.com/fmsouza/xless/pull/204)
([security.md](../security.md#in-wsl)).

**On a Mac.** `prepare` to `finalize` run in a second xless under `sandbox-exec`, with rules that xless writes from
`Sources/XlessCore/BuildSandbox.swift` (what the build reads and writes, what it may not touch, which sockets stay closed). There
is no switch that turns it off ([security.md](../security.md#an-overlays-build-on-a-mac)). That page also gives its limits: Apple
calls `sandbox-exec` deprecated, and launchd does some of what the build asks.

**What Linux already has to build on:** `Sources/CXlessProcess/CXlessProcess.c` (1,521 lines: the spawn, `PR_SET_NO_NEW_PRIVS`,
`PR_SET_SECCOMP`, `PR_SET_CHILD_SUBREAPER`), and `BuildSandbox`'s model of paths. The Mac's native overlay build
([#206](https://github.com/fmsouza/xless/pull/206): +2,517/−218, 70 files) is the template: `Sources/xless/NativeOverlay.swift`
(275 lines), `MacNative.swift` (121), `BuildSandbox.swift` (157), their tests (117 and 226 lines) and
`Tests/shell/overlay-native.test.sh` (327).

**Candidates.** None was tried with xless; a spike (Stage 1 below) would measure each.

1. **bubblewrap, or xless's own user, mount and PID namespaces.** A mount namespace could hide `$HOME`, the store and the
   *pathname* sockets (`docker.sock`, an ssh agent's, the xless agent's), if every directory that holds one is covered, and could put the `PlistBuddy` shim at `/usr/libexec/PlistBuddy`
   without root. It needs unprivileged user namespaces. Ubuntu since 23.10 restricts them through AppArmor
   (`kernel.apparmor_restrict_unprivileged_userns`; **not measured here**), and whether 24.04's `bwrap` has a profile that allows them is
   **unverified**. Docker's default seccomp profile blocks new namespaces inside a container (per Docker's documentation;
   **not measured here**).
2. **Landlock.** Unprivileged, no namespaces, Linux 5.13 or later (per the kernel's documentation; **not measured here**). It is believed **not** to restrict `connect()` to a pathname
   Unix socket, so `docker.sock` would stay reachable for a user in the `docker` group, which is as good as root
   (**unverified**). Scoping abstract sockets and signals needs Landlock ABI 6 (Linux 6.12; the one host measured below has it).
3. **No sandbox:** document the two-job separation. It is documented today for `xless.yml` apps only
   ([ci.md](../ci.md#in-two-jobs)); for an overlay app ci.md sends you to `xless run --docker --config`, so it would need new docs.

**Measured on one machine only** (the maintainer's: Debian 13, Linux 6.12.121, x86_64, 2026-12-08):
`/sys/kernel/security/lsm` lists `landlock` and `apparmor`; the Landlock ABI is 6; `unshare --user --map-root-user --mount true`
works; `bwrap --unshare-user --unshare-pid --ro-bind / / --tmpfs "$HOME" …` runs and lists nothing in the home directory (sockets
outside `$HOME`, such as `docker.sock`, were not looked at); the
`apparmor_restrict_unprivileged_userns` sysctl does not exist on this kernel. Ubuntu was not measured.

## The issue's pros and cons, checked

- **"Tauri, Cargo and React Native apps need Swift Build, the Xcode tool shims, …"** Only React Native needs Swift Build. Tauri
  and Cargo builds do not run it (`OverlayNeeds.swift:20-25`) and are already allowed on a bare host that has rustup (and Node),
  though untested there. Tauri still needs the LLVM tools and the `xcrun` shim, and a macOS DMG the DMG tools.
- **"No image to build, keep or publish per release; nothing of xless's in a registry."** Nothing is published today. The image is
  built on the user's machine ("Nothing here pushes an image", `Makefile:20`), and [images.md](../images.md) says its licences
  "have not been reviewed for publishing", so it stays off registries. What would go is the local build: about 6.5 GB of image and
  0.3 and 0.8 GB of kits on arm64, their build cache, and the maintainer's `make images` and `make test-image`.
- **"Simpler CI: no Docker daemon needed on the runner."** The repository's CI already builds no image: "Linux CI never touches an
  Xcode, an SDK or an image" (`CONTRIBUTING.md:57`). `linux-tests` runs in `swift:6.4.0-jammy`, which would stay. A user's CI needs
  a runner of its own for any Linux build anyway, since the SDK may not go to GitHub's runners ([ci.md](../ci.md#the-runner)).
  Docker on it is optional for an `xless.yml` app already; for an overlay app it is needed today, and that is what native builds
  would remove. So the gain is real for overlay apps and small otherwise. The cost: a sandbox test has to run on a bare runner, not in a container
  (candidate 1 above).
- **"Swift Build must be compiled or shipped for each."** It is already compiled at setup, as a pack part
  (`scripts/pack-swift-build.sh`; the step at `PackPlan.swift:144-150`, its estimate "~10 min" at `:30`). A native setup skips it only because the host has no
  shims, and the release tarball already ships them.
- **"The kits, and their pinned versions, go away."** Only if nothing replaces them. The pins could move to `versions.env` and the
  same downloads and compiles run at setup ([Stage 2](#a-staged-path)).
- **A missing con: the Mac loses its answer for untrusted code.** [security.md](../security.md#an-overlays-build-on-a-mac) tells
  Mac users "When you do not trust an app's code, build it with `--docker`". A removal takes that away on the Mac too, where
  `sandbox-exec` is deprecated and launchd answers the build.
- **The `image:` / `XLESS_IMAGE` con, and what it also takes.** An `xless.yml` app whose build has an image of its own gets, with
  `--docker`, a build container without secrets, separate from the one that signs
  ([security.md](../security.md#a-build-that-means-harm)). A removal takes that untrusted-code answer away on Linux too, not only
  the choice of image.
- **The reproducibility con.** The image fixes the system the build runs on; natively, outputs on two distributions are equal only
  as far as Stage 3's criterion 1 shows them to be. Nothing measures this today.
- **A missing con: another architecture.** With Docker, an image and a pack for the other architecture are prepared under
  emulation ([images.md](../images.md#another-architecture)). Natively, Swift Build is "Compiled on the machine of the arch it is
  for" (`scripts/pack-swift-build.sh`'s header), so a host prepares only its own architecture's Swift Build part.
- **A missing con: #200.** [#200](https://github.com/fmsouza/xless/issues/200) (builds on Windows through WSL) plans "Later: Docker
  Engine inside that distribution, for Tauri, React Native and Cargo". Native overlay builds in WSL would replace that step, and
  its plan would change.
- **Prerequisite done.** Step 1 of the issue's order, the Xcode packs and the one lookup, is merged:
  [#210](https://github.com/fmsouza/xless/pull/210) (one generic image, the Xcode as a reusable pack: `XcodeEnvironment`,
  `XcodeStore`), on top of [#193](https://github.com/fmsouza/xless/pull/193) (the kits). Native and `--docker` runs both use packs. Still open: [#22](https://github.com/fmsouza/xless/issues/22) (packs
  from the Apple-silicon Xcode 26.2 download).

## Open questions, answered

### Secrets on Linux: a sandbox, or the pipeline's separation?

**Recommended: a sandbox, in tiers, and the separation documented for overlay apps as well.** Namespaces (bubblewrap or xless's own) where
unprivileged user namespaces work; Landlock and seccomp where they do not, with the socket gap said in one line; and an overlay
build refused where neither can be set, since a Mac has no off switch either. The refusal names the ways out: run inside a
container (the example Dockerfile), or the two-job pipeline, which would then be documented for overlay apps too. Docker mode
should be removed only once this exists.

Evidence: the security pages above, and xless's own precedent of refusing to start what it cannot confine
(`ChildProcess.swift:77-78`: in WSL a tool is not started without its seccomp filter). **Unverified:** every kernel and
distribution fact in [the candidates](#keeping-the-secrets-from-the-build) beyond the one machine measured.

### Supported Linux: Ubuntu 22.04 and 24.04, arm64 and x86_64, only?

**Recommended: yes, as the tested and supported set, with glibc.** A `noble` job would join `linux-tests`, which runs in `jammy`
only today. Debian 12 and 13 would be "known to work" once tried; the docs already say "Debian and Ubuntu are tested"
([native-install.md](../native-install.md#what-it-needs)), but overlay builds on Debian are **unverified**. It can be this narrow
because the pack's toolchain is swift.org's Ubuntu 22.04 build on every host: what varies is what is compiled on or taken from
the host, and the recipe hash of what is compiled must name the host's distribution.

### Swift Build natively: compiled at setup, or prebuilt?

**Recommended: compiled at setup.** It is the existing mechanism (`scripts/pack-swift-build.sh`, about 10 minutes), with its
sources pinned by SHA-256 (`versions.env`'s `SWB_*`). Prebuilt would mean xless publishing one build for each of the 10 Swift
releases that packs use (`SWIFT_TOOLCHAIN_*` in `versions.env`: 6.2.0, 6.2.1, 6.2.3, 6.2.4, 6.3.0 to 6.3.3, 6.4.0, 6.4.2), times 2
architectures, times each distribution, plus hosting and a licence review that the image never had.

### How long Docker mode stays alongside native builds

**Recommended:** until every go criterion of Stage 3 holds. After that, at least one release that warns on `--docker`,
`xless docker`, `setup --docker` and `image:` / `XLESS_IMAGE`, and at least 8 weeks (releases are nightly, so time, not a count of
releases, is the unit), before a removal marked breaking (`!`: the next minor while the major is 0,
[CONTRIBUTING.md](../../CONTRIBUTING.md#versions-and-releases)). After the removal `xless clean` would still remove what is left:
the image (about 6.5 GB), the kits and the pack volumes (6.7 to 7.3 GB each).

## A staged path

Effort figures are estimates; the merged PRs named are the analogues.

- **Stage 0: this evaluation.** About a day.
- **Stage 1: spike, a Linux build sandbox.** Measure bubblewrap, user namespaces and Landlock (its ABI; `connect()` to a pathname
  socket; reading `/proc/<pid>/environ` of a process outside; `docker.sock`) on Ubuntu 22.04 and 24.04 and Debian 12 and 13,
  arm64 and x86_64, on a bare runner and in a container. It would be written up as `docs/research/linux-build-sandbox.md`.
  **Go** if at least one tier keeps the build from `~/.config/xless`, the store, `~/.ssh`, the xless agent and `docker.sock` on
  default Ubuntu 22.04 and 24.04 installs, without root. **No-go:** Docker would stay the way to build untrusted code, Stage 2 could
  still go ahead for trusted code, and removal would be dropped. Small to medium: 2 to 4 days.
- **Stage 2: native overlay builds on Linux.** Swift Build and the shims through setup; the LLVM and DMG tools;
  `SWIFT_DETERMINISTIC_HASHING` for xless and its tools; the `PlistBuddy` refusal; the host's distribution in the recipe hash; and native kits
  (`setup --with tauri|react-native`: Node and rustup-init downloaded, Ruby, Bundler and hermesc compiled, their pins moved from
  the Dockerfiles to `versions.env`). Large: about +2.5k to 4k lines (compare [#35](https://github.com/fmsouza/xless/pull/35), the
  native setup, +1,314/−350, and #206, +2,517/−218).
- **Stage 3: the Linux sandbox** in the `NativeOverlay` path: a Linux `BuildSandbox`, and a CI job on bare `ubuntu-22.04` and
  `ubuntu-24.04` runners. Large: about +2.5k to 4k lines (compare #206, and #204 at +1,530/−85). **Go criteria for Stage 4, all
  required:**
  1. the Tauri, Cargo and React Native samples (and the React Native simulator build) build natively on Ubuntu 22.04 and 24.04,
     arm64 and x86_64, and their output equals the `--docker` build of the same commit and pack, or every difference is
     allow-listed;
  2. a recorded TestFlight run from native Linux for each overlay kind;
  3. sandbox tests in CI prove the denials of Stage 1;
  4. the example Dockerfile (Ubuntu, `install.sh`, `xless setup`) is built in CI up to the setup;
  5. #200's plan is updated.
- **Stage 4: deprecate, then remove.** The deprecation release is small. The removal is medium: mostly mechanical, but it
  rewrites the Docker parts of `security.md`, [ci.md](../ci.md#in-the-image) and `images.md`, and moves `docker/shims` and
  `docker/toolchain` (moving the toolchain files makes every pack stale).

## Proposed follow-ups

Each is proposed, not planned (no issue yet).

1. **Spike: a Linux build sandbox** (Stage 1).
2. **Native Linux overlay builds**: Swift Build, the shims, the LLVM and DMG tools, native kits (Stage 2).
3. **A Linux build sandbox for native overlay builds** (Stage 3).
4. **Deprecate, then remove, Docker mode** (Stage 4), blocked by 2 and 3.
5. **Make native Linux builds' binary property lists reproducible** (`SWIFT_DETERMINISTIC_HASHING=1` for xless and the tools it
   starts, or keys written in a fixed order): small, and independent of the rest.

## Method

Measured at `d271a87` (equal to `origin/main`), 2026-12-08, from the repository root:

- Lines and files: `git ls-files <paths> | xargs wc -l`, and `wc -l` of the files named in the tables.
- Mentions: `git ls-files 'Sources/*.swift' | xargs grep -li docker | wc -l` (71), the same for `'Tests/*.swift' 'Tests/shell/*'`
  (73 of 418), `git ls-files 'docs/*.md' | xargs grep -li docker` (33 of 51), and `grep -ci docker docs/<page>.md` (lines, not
  occurrences). The "mixed" share: `grep -ciE 'docker|image|container|volume|kit|mount|tmpfs'` per file.
- The analogue PRs: `gh pr view <n> --json additions,deletions,changedFiles,mergedAt`.
- The host: `cat /sys/kernel/security/lsm`, `uname -r`, `/etc/os-release`, the `unshare` and `bwrap` commands above, and
  `syscall(444, NULL, 0, 1)` (`landlock_create_ruleset` with `LANDLOCK_CREATE_RULESET_VERSION`, which returns the ABI) through
  Python's `ctypes`.

Every file:line above is at `d271a87`. `main` moves, so the counts will drift.
