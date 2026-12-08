# Tauri v2 apps (iOS and macOS)

xless builds a [Tauri v2](https://v2.tauri.app/) iOS app on Linux and ships it to TestFlight, and a Tauri v2 macOS app as a notarized DMG ([macOS](#macos)), with no Mac and no Xcode on the build machine; or [on a Mac](native-install.md#tauri-cargo-and-react-native-apps-on-a-mac) with the Xcode that is installed. The app repository stays untouched: everything xless needs to know lives in an **overlay** file kept outside it.

```sh
xless run --docker --config ~/ci/my-app.overlay.yml
```

## Try the sample

The source repository has a small Tauri app, `samples/HelloTauri`, with an overlay. With the images from
`xless setup --docker` ([build.md](build.md#in-docker)), build it up to `finalize`, unsigned and with no Apple account:

```sh
git clone https://github.com/fmsouza/xless.git
xless run --docker --config xless/samples/HelloTauri/xless.overlay.example.yml --build-number 1.0.0.2026101601 --to finalize
```

The first build downloads Rust and compiles the app's dependencies, which takes several minutes. The app ends up in
the work copy under `~/.cache/xless/work/`, in `.xless/build/ios/final/`.

## What is supported

- **Contract.** xless reproduces `tauri ios build` for **Tauri 2.12.x** (`tauri` crate and `@tauri-apps/cli`, both read from the lockfiles). Another version stops at `prepare` with "outside the contract xless supports". The measurements behind the contract are in [research/tauri-ios-contract.md](research/tauri-ios-contract.md).
- **Project.** The app repository must already be initialised with `tauri ios init`: `src-tauri/gen/apple/project.yml` is committed. xless supports the subset of `project.yml` that `tauri ios init` generates; an unsupported key is refused with its name, and so is a build script it does not know ([`scripts:`](#overlay-reference)).
- **Build.** Release, arm64, device only. xless runs the frontend build command, compiles the Rust library (`cargo`) and the Swift packages for `aarch64-apple-ios`, and links the app. Then the usual stages: assets, finalize, sign, package, upload and TestFlight delivery ([pipeline.md](pipeline.md#stages)).
- **Dependencies.** CocoaPods is not run. A pod that is a prebuilt binary is declared as a [`binaryDependencies`](#overlay-reference) entry (url, sha256 pin). Git submodules in the app repository are refused.
- **Not supported.** Simulator and debug builds, x86_64 (iOS), Android, external TestFlight groups, App Store submission.
- **dSYMs.** With debug info in the release profile of the app crate (`debug = "line-tables-only"` under `[profile.release]` of the workspace root's `Cargo.toml`, usually `src-tauri/Cargo.toml`), `package` zips the dSYM next to the package ([dSYMs of Rust apps](pipeline.md#dsyms-of-rust-apps)).

## Requirements

- To sign and upload: the one-time Apple setup from [bootstrap.md](bootstrap.md) (API key, distribution certificate), plus its keys in the secret store (or, in CI, the variables under [One command: TestFlight](signing-and-testflight.md#one-command-testflight)).
- The xless image and the Xcode's pack (`xless setup --docker --xcode …`, [build.md](build.md#in-docker)). The `tauri` kit on top of the image (Node, pnpm and Rust's installer) is built by the first run that needs it, or by `xless setup --docker --with tauri` ([images.md](images.md#what-there-is)).
- The app repository is a git checkout. xless copies the **tracked** files of `source:` (and only those) into a work copy under `~/.cache/xless/work/<overlay name>`; the source is never written to. Commit `gen/apple`, the lockfiles and the files the overlay refers to. Untracked and ignored files are not copied: a file the app's `build.rs` downloads into the tree and git ignores (a model, for example) is downloaded again in the work copy, so such a build needs network access.
- A work copy belongs to one source. The first sync records the source in `.xless/source` of the work copy, and a later run of an overlay with the same file name but another source stops at `prepare`; rename one overlay file or delete the work copy.
- The work copy keeps its build outputs between runs. They are tied to the Xcode pack that built them: the work copy records that pack in `.xless/pack` (its name and the recipe hash of each part), and when a build uses another pack, or the same one prepared by another recipe, it first removes cargo's outputs for the Apple targets (`target/<triple>`, the output of build scripts included) and the Swift packages' build (`.xless/swift`), logging `the work copy's outputs were not built with this Xcode pack (…)`. A work copy with no record, made by an older xless, is treated the same way once. Natively on Linux, cargo takes its target directory from your environment (`CARGO_TARGET_DIR`, or `build.target-dir` in a cargo config): when that is outside the work copy, the directories removed on a change of pack are its `aarch64-apple-ios`, `aarch64-apple-darwin` and `x86_64-apple-darwin`, whatever else built into them; leave it unset for an overlay's build, or give each app a target directory of its own. On a Mac, natively, the build uses your own Xcode and records `(xcode)`: native and `--docker` runs share the work copy, so each switch between them builds those outputs again (natively the log says `the work copy's outputs were not built with this Mac's Xcode: removed …`).

## The overlay

A starting point is [samples/HelloTauri/xless.overlay.example.yml](../samples/HelloTauri/xless.overlay.example.yml):

```yaml
type: tauri
source: ~/projects/my-app               # the app repository (or a directory inside a git checkout)
bundleID: com.example.myapp
teamID: ABCDE12345
version: tauri
build: dated
privacyManifest: PrivacyInfo.xcprivacy  # next to this file
usesNonExemptEncryption: false
testflight: { groups: [Internal] }
```

### Overlay reference

Relative paths in the overlay (`source`, `privacyManifest`) resolve against the **overlay file's directory**; `~` is expanded. A path in an overlay that points into the app (such as `assets`) is relative to the work copy.

| Key | Meaning |
|---|---|
| `type` | Required. Must be `tauri`. |
| `source` | The app repository, read-only. Required unless `--source <dir>` (or `$XLESS_SOURCE` with `xless run --docker`) gives it. It may be a subdirectory of a git checkout. |
| `tauri.dir` | Directory holding `tauri.conf.json` and `Cargo.toml`. Default `src-tauri`. |
| `tauri.features` | Cargo features, as `tauri ios build --features`. They apply to the macOS build too unless `macos.features` is set. |
| `bundleID` | Required. The iOS bundle ID. It overrides the `identifier` in `tauri.conf.json`. |
| `teamID` | Required. The 10-character Apple team ID. |
| `version` | `tauri` (default): `CFBundleShortVersionString` comes from `tauri.conf.json`. Or an explicit version. |
| `build` | `dated` (default): `CFBundleVersion` is `<version>.<YYYYMMDDNN>`, chosen above every build of that version already in App Store Connect (see [build numbers](#build-numbers)). Or an explicit build number. |
| `ios.product`, `ios.minimumOS`, `ios.entitlements` | Overrides for the product name, minimum iOS version and entitlements file. |
| `ios.extensions` | App extensions the iOS app embeds, each `{path, bundleID, entitlements}` (entitlements relative to the source, like `ios.entitlements`), as in [xless.yml](xless-yml.md#app-extensions): `xless provision` registers and provisions them, `sign` signs each with its entitlements. The Tauri build does not embed extensions: declare only those the built app holds. |
| `assets` | An asset catalog (`.xcassets`) to use instead of the one in `project.yml`. |
| `launchStoryboard` | A launch storyboard to use instead of the one in `project.yml`. |
| `infoPlist` | iOS only. A plist file in the work copy used in place of the target's own Info.plist as the source of the keys merged into the generated one. The macOS build never reads it (it holds Xcode placeholders such as `$(EXECUTABLE_NAME)`); use `macos.infoPlist`. |
| `privacyManifest` | A `PrivacyInfo.xcprivacy` copied into the app. `finalize` requires one for App Store builds. |
| `usesNonExemptEncryption` | `ITSAppUsesNonExemptEncryption`, stamped at `finalize`. App Store Connect asks about export compliance when it is missing. |
| `provisioningUpdates` | `false`: `sign` changes nothing on the Apple account, and fails with exit 24 and the list when it would have to ([signing-and-testflight.md](signing-and-testflight.md#what-sign-changes-on-the-account)). Default `true`; the key without a value is refused. |
| `xcode` | The Xcode whose SDK must build the app, e.g. `"26.2"`; the build uses that Xcode's pack (`xless setup --docker --xcode …` prepares it; `xless run --docker` gives it to every container, read-only), and a missing or stale one stops `prepare` and `build` (exit 2); app code compiles with an open-source Swift release matching that Xcode's Swift ([react-native.md](react-native.md#pinning-the-xcode-sdk)). Default: the newest Xcode there is a pack of. |
| `image` | An image of your own for the build step ([images.md](images.md#an-image-of-your-own)), already built on this machine. The steps with the secrets run in the xless image. `XLESS_IMAGE` wins over it. Default: the `tauri` kit. |
| `linkFlags` | Extra linker flags for the app, for example `["-ObjC"]`. |
| `binaryDependencies` | iOS only (`prepare --platform macos` does not install them). List of prebuilt dependencies that replace CocoaPods. Each has `url` (https), `sha256` (pinned, 64 hex), `extract` (path inside the archive), `to` (relative path in the work copy), optionally `fixes: { minimumOSVersion: "16.0" }` (rewrites the MinimumOSVersion of the framework's Info.plist) and `linkFlags` (flags this dependency needs). Downloads are cached by hash in `~/.cache/xless/downloads`. An `embed: true` dependency whose framework binary is a static archive is linked but not embedded (the build prints a note); rcodesign cannot sign such a framework, and the code is already in the executable. |
| `scripts` | Maps the name of a `project.yml` build script that is not Tauri's own "Build Rust Code" to `ignore`. xless does not run `project.yml` scripts; one that is not listed stops `prepare`. Only ignore a script whose job xless already does or that does not matter for a release. |
| `testflight` | `groups`, `whatToTest`, `locale`: as in [xless.yml](xless-yml.md#testflight). |

### Capabilities

xless enables the bundle-ID capabilities that the App Store Connect API can enable: every capability with an entitlement key, on iOS and macOS (Push Notifications, iCloud, Sign in with Apple, Associated Domains, App Groups…; [the full list](apple-account.md#what-sign-enables)), and `xless bundle-ids capabilities` lists or changes them by hand. It cannot create or assign an app group or an iCloud container; one missing from the profile stops `sign` with the [`xless app-groups` / `xless icloud-containers`](apple-account.md#xless-app-groups-and-xless-icloud-containers) commands that fix it. The increased memory limit (`com.apple.developer.kernel.increased-memory-limit`) is not one of them: it is portal-only. Enable it with `xless bundle-ids capabilities <bundle-id> enable INCREASED_MEMORY_LIMIT` (Apple ID web session), or let `sign` do it after `xless auth login --keep` ([portal-only capabilities](apple-account.md#xless-bundle-ids)). Then run `sign` (or `ship`) again; xless refreshes the provisioning profile once to pick the capability up, and stops with the command that enables it if the profile still lacks it.

### Build numbers

With `build: dated`, `prepare` and `build` ask App Store Connect for the builds of this version and pick `<version>.<YYYYMMDDNN>` above all of them (`NN` counts the day's uploads), so a build never sorts below an existing one. The number is recorded under `.xless/build/ios/build-number` in the work copy and reused by every later stage of the run, so credentials (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`) are needed from `prepare` on. `XLESS_BUILD_NUMBER` or `--build-number` replaces the lookup with an explicit number and no App Store Connect call is made (this is how `make test-tauri-linux` and the sample above run without credentials). With `build: dated` the override must itself be `<version>.<YYYYMMDDNN>` for the app's version, for example `XLESS_BUILD_NUMBER=1.0.0.2026101501`: a bare number such as `2026101501` would sort above every dated build and block the version, so it is refused. An override given to a run that starts is recorded like a looked-up number, so later stages run without it use the same one. When the app has no App Store Connect record yet, the lookup finds no builds and starts at `NN` = 01 (see [the app record](#creating-the-app-store-connect-app-record)). `xless run --docker --config` does not default `XLESS_BUILD_NUMBER`; set it yourself to override `dated`.

## Creating the App Store Connect app record

Same as for any app: `xless provision apply`, or [bootstrap.md](bootstrap.md#5a-bundle-id) 5a and 5e.

1. Register the bundle ID from the overlay (`bundleID`) with `xless bundle-ids create <bundleID>`, or run `xless ship --config <overlay>` once: `sign` registers it, and the run stops at `upload` with "no app record".
2. Create the record with `xless apps create --bundle-id <bundleID> --name "<name>" --sku <SKU> --locale en-US` ([`xless apps`](apple-account.md#xless-apps); Apple ID sign-in), or in App Store Connect (Apps, **+**, New App: that bundle ID, iOS, and a name).
3. Add your testers to the TestFlight group named in `testflight.groups` (App Store Connect users, for an internal group: `testflight.testers`, or [`xless testflight testers add`](apple-account.md#xless-testflight)), then resume with `xless upload --config <overlay>`, or run the command again.

Try a new overlay against a separate test app record first. A build number uploaded to a record cannot be reused or lowered.

## Shipping

```sh
xless run --docker --config ~/ci/my-app.overlay.yml [extra xless ship args, e.g. --from upload]
```

The app's build runs third-party code (npm scripts, `build.rs`, proc-macros), so it never runs next to a secret; a run uses three containers, the first and the last in the xless image and the second in the `tauri` kit on it (`image:`, or `XLESS_IMAGE`, names [another image](images.md#an-image-of-your-own) for the second):

1. `xless tauri next-build --config <overlay> --source <source>`, with the App Store Connect key only: prints the next `dated` build number (a read-only query; nothing is written). Skipped when `XLESS_BUILD_NUMBER` or `--build-number` is given, or when resuming after `build`.
2. `xless ship --to finalize` with that number in `XLESS_BUILD_NUMBER` and **no** secret file or variable: prepare, build, assets, finalize.
3. `xless ship --from sign` with the secrets: sign, package, upload. No build code runs here.

`--from <stage>` and `--to <stage>` among the extra arguments choose which of the steps run (`--from upload` runs only step 3); other extra arguments go to both `ship` steps. Options and variables are the ones of [One command: TestFlight](signing-and-testflight.md#one-command-testflight), plus:

- **Mounts.** The source goes read-only to `/source`, the overlay's folder read-only to `/config`, so a relative `privacyManifest` resolves, and `--source /source` replaces the overlay's own `source:` inside the container. Keep the overlay in its own directory: the folder is visible to the build, so the run stops (exit 2) when it or the source holds `testflight.env` or one of the secret files. Files are compared by inode, so neither a symlink nor another spelling of the path (letter case on macOS) hides one. It also refuses (exit 2) to mount `/`, your home directory or a directory above it as the source or the overlay's folder. On a Mac, natively, the same holds for what the build's sandbox opens. Natively on Linux nothing is mounted, and these checks are skipped. Caches (step 2): `~/.cache/xless/work` and `~/.cache/xless/downloads`, and the docker volumes `xless-rustup` and `xless-cargo` for the Rust toolchains; step 3 mounts only the work copy. The first build downloads Rust and compiles the whole dependency graph, which takes several minutes and several GB; later builds are incremental.
- **Source override.** `XLESS_SOURCE=<dir>` takes the place of the overlay's `source:`.
- **Overlay path.** A leading `~/` is expanded even when your shell leaves it alone (`make testflight CONFIG=~/…` under zsh, from a source checkout).
- **On a Mac**, `xless run --config` without `--docker` builds with the Mac's own rustup, Node and Xcode ([native-install.md](native-install.md#tauri-cargo-and-react-native-apps-on-a-mac)), in [a sandbox](security.md#an-overlays-build-on-a-mac). swift-rs then compiles the Swift of Tauri and of its plugins itself, as it does with `tauri ios build`; `SwiftRs` is pinned as in the images, what else the plugins' packages depend on is resolved by SwiftPM.
- **Native, on Linux.** Without `--docker`, `xless run` builds an overlay where its tools are: an Xcode pack, rustup and Node; where one is missing it names it and stops (exit 2). A container of the `tauri` kit's image has them all ([images.md](images.md#using-the-image-directly)). The same three steps run then without docker; step 2 runs without the secret variables, but secret *files* stay readable to the build, which runs as your user. On a host of your own the build also needs what the image adds to xless: Node 24 with corepack, LLVM binutils (the distribution's `llvm` package plus `llvm-libtool-darwin`, as `docker/Dockerfile` and `docker/tauri/Dockerfile` install them) and the `xcrun` shim from `docker/shims/` first on `PATH`. `xless setup` (native) installs none of these, and native Tauri builds on a host are untested.

Without `xless run`, each step is a command: `xless prepare|build|assets|finalize|sign|package|upload --config <overlay> [--source <dir>] --platform ios`. `build` runs `prepare` first. `xless ship` takes `--from <stage>` and `--to <stage>` to run a range, and `xless tauri next-build --config <overlay> [--source <dir>]` prints the build number the next run would use (read-only). Exit codes are the ones in [pipeline.md](pipeline.md#stages), with `prepare` = 19.

## macOS

`xless run --docker --config ~/ci/my-app.overlay.yml --platform macos` (from a source checkout: `make dmg CONFIG=…`) builds the app for `aarch64-apple-darwin` and `x86_64-apple-darwin`, merges the two into one universal `.app`, signs it with a Developer ID Application certificate and the hardened runtime, wraps it in a DMG, notarizes the DMG with Apple, staples the ticket and checks that the stapled ticket is in the DMG's signature. It prints the path of `<Product>_<version>_universal.dmg` last. It uses the same overlay as iOS (`bundleID`, `teamID`, `version`, `build`, `tauri`, `usesNonExemptEncryption`), plus an optional `macos:` block; the overlay is read for `--platform macos`, so one overlay can serve both platforms.

```yaml
macos:
  product: My App                  # default: productName from tauri.conf.json
  minimumOS: "11.0"                # default: bundle.macOS.minimumSystemVersion, else 10.13
  entitlements: macos.entitlements # default: bundle.macOS.entitlements; relative to this file
  infoPlist: macos.Info.plist      # optional; merged last into Info.plist; relative to this file
  features: [desktop-tray]         # optional; replaces tauri.features for macOS ([] for none)
```

The top-level `infoPlist` and `binaryDependencies` are iOS-only: the macOS build ignores them. `tauri.features` applies to the macOS build unless `macos.features` is set, so an iOS-only feature (such as `ipad`) needs `macos.features` without it. `CFBundleVersion` is always the overlay's `build:` (stamped at `finalize`); `bundle.macOS.bundleVersion` in `tauri.conf.json` is ignored.

`tauri.conf.json` is read with `tauri.macos.conf.json` merged over it, as `tauri build` does. xless reproduces the app `tauri build --target universal-apple-darwin --bundles app,dmg` produces for Tauri 2.12.x: `Info.plist` (category, file associations, icon, `LSMinimumSystemVersion`), `bundle.resources` (a list or a source-to-target map, globs included), `bundle.macOS.frameworks` and the other documented bundle keys.

**Prerequisites.**

- The one-time setup from [bootstrap.md](bootstrap.md#5c-developer-id-application-key-a-notarized-mac-app), step 5c: `xless sign bootstrap --type developer-id --out devid-key.pem` creates the Developer ID Application key and certificate. Point `XLESS_DEVID_KEY_FILE` at the key.
- The App Store Connect API key, as for iOS (`ASC_KEY_ID`, `ASC_ISSUER_ID_FILE`, `ASC_KEY_P8_FILE`). On macOS it is used for two things only: finding the Developer ID certificate (a read-only lookup) and notarization. No distribution key is needed (`XLESS_DIST_KEY_FILE` can stay unset).
- The xless image (from `xless setup --docker`), which also carries the tools that build the DMG (`mkfs.hfsplus`, `hfsplus` and `dmg`; there is no `hdiutil` on Linux). On a Mac, natively, `diskutil` makes it.

**Build numbers.** There is no App Store Connect build for a Developer ID app. With `build: dated` the build number is `<version>.<YYYYMMDDHHmm>` (UTC), taken from the clock when a run starts and recorded in the work copy; `XLESS_BUILD_NUMBER` or `--build-number` (same form) replaces it. `xless run --docker --config … --platform macos` skips the `next-build` step and never contacts App Store Connect before signing.

**Key separation.** As for iOS, the app's build runs third-party code and never runs next to a secret:

1. `xless ship --platform macos --to finalize` with no secret file or variable: prepare, build (both architectures), assets, finalize.
2. `xless ship --platform macos --from sign --to package` with `XLESS_DEVID_KEY_FILE` and the App Store Connect key: sign, then package (build the DMG, sign it, notarize, staple, check the stapled ticket). No build code runs here.

`--from <stage>` and `--to <stage>` among the extra arguments choose the steps; `--from package` reuses the signed app (for example to retry a notarization that failed on the network). The overlay's folder must not hold the Developer ID key either. Exit codes are those of the pipeline: prepare 19, build 12, finalize 14, sign 15 (24 with provisioning updates off), package 16. A notarization the service rejects is a `package` error (16) that names the submission; so is a DMG whose signature has no stapled ticket after `notary-submit --staple` (`rcodesign staple <dmg>` retries the staple alone).

**Known gaps** ([research/parity-known-gaps.md](research/parity-known-gaps.md#tauri-macos)):

- The DMG has a default layout: the app and an `/Applications` link on a plain volume, with no background image, window size or icon positions (tauri-bundler's create-dmg drives Finder for those), and no custom volume icon.
- Updater artefacts (`.app.tar.gz`, signatures) and the other bundle targets (`pkg`, `msi`, AppImage) are out of scope.
- A `bundle.macOS.frameworks` entry whose binary is a static archive is linked, not embedded (as on iOS). The overlay's `binaryDependencies` are not installed for macOS.
- Per-target `bundle.resources` that differ between the two architectures are merged into one universal file when each copy is a thin Mach-O; any other difference stops the build.
- The binary is stripped by the linker (`-Wl,-x`: local symbols dropped), not by `strip`; cargo's own strip is off.

`xless tauri inspect --config <overlay> --platform macos` prints what a macOS build would do: the identity, the resources, the file associations, the targets and the dated number form. See [below](#xless-tauri-inspect).

## `xless tauri inspect`

```sh
xless tauri inspect --config my-app.overlay.yml [--source <dir>] [--platform ios|macos]
```

Prints, read-only (nothing is written, `cargo` is not run), what a build would do: the resolved identity (bundle ID, version, minimum OS), whether the Tauri and CLI versions are in contract, the target's sources and system libraries, how every `project.yml` script is handled (`built-in`, `ignore` or `UNHANDLED`; a `built-in` script, the one that runs `tauri ios xcode-script`, is printed in full, because xless does that step itself and executes nothing else of it), the binary dependencies and the next dated build number (only when App Store Connect credentials are set). With `--platform macos` it prints the macOS resolution instead (product, minimum macOS, bundle ID, version, the cargo features (`(macos.features)` when that key set them), the `macos.infoPlist`, the dated build number form `<version>.<YYYYMMDDHHmm>` chosen when a build starts, the `bundle.resources` targets, the number of file associations, the linker wrapper names and the two targets) and never contacts App Store Connect. Run it first when a `prepare` error is unclear.

## Linux parity test

From a source checkout, `make test-tauri-linux` builds `samples/HelloTauri` through `finalize` in the `tauri` kit's image (no credentials, no signing) and compares the result with `samples/HelloTauri/reference/reference.json`, recorded from `tauri ios build` on a Mac: linked libraries, platform and minimum OS, rpaths, files and Info.plist. It exits non-zero on any difference not listed in `samples/HelloTauri/reference/allowed-gaps.txt`; the gaps are explained in [research/parity-known-gaps.md](research/parity-known-gaps.md#tauri-ios).

`make test-tauri-linux` runs the iOS test; `scripts/test-tauri-linux.sh --platform macos` builds the universal app through `finalize` and compares it with `samples/HelloTauri/reference/macos/reference.json` (gaps in `reference/macos/allowed-gaps.txt`), then builds an unsigned DMG of it (no signing, no notarization, no secrets) and checks its file name and root listing against `reference/macos/dmg.json`.

Other architectures, Xcodes and references: `ARCH=amd64` runs the amd64 image (under emulation on an arm64 host); its work and Rust volumes get the suffix `-amd64` when that is not the host's architecture. `XLESS_XCODE_PIN` picks the Xcode whose pack builds. `XLESS_TAURI_OVERLAY` (default `samples/HelloTauri/xless.overlay.example.yml`, relative to the repository) picks the overlay; the work copy is named after the file, so another overlay's sits next to the example's. `XLESS_TAURI_REFERENCE` (default `samples/HelloTauri/reference`, absolute or relative to the repository) picks the Mac reference. It is laid out like the default one (iOS at its top, macOS in `macos/` with `dmg.json`), and each half needs its own reviewed `allowed-gaps.txt`: `make tauri-reference` writes none, so copy the 27.0 one and review it against the new reference. The script checks these files before it starts docker. For Xcode 26.2:

```sh
XLESS_XCODE_PIN=26.2 XLESS_TAURI_OVERLAY=samples/HelloTauri/xless.overlay-26.2.yml \
  XLESS_TAURI_REFERENCE=samples/HelloTauri/reference-26.2 scripts/test-tauri-linux.sh [--platform macos]
```

No 26.2 reference is committed yet: recording it, and the amd64 and 26.2 runs, are the steps of [acceptance-tauri-amd64-26.2.md](acceptance-tauri-amd64-26.2.md).

## Troubleshooting

Errors read `[stage] cause — fix`. Exit codes: config 10, prepare 19, build 12, assets 13, finalize 14, sign 15 (24 with provisioning updates off), package 16, upload 17.

| Exit | Stage and message | What to do |
|---|---|---|
| 10 | `[config] overlay … is invalid` / `teamID` / `bundleID` / `sha256` | The overlay does not match [the reference](#overlay-reference); the message names the key. |
| 10 | `[config] cannot read overlay`, `has no source` | Check the `--config` path; set `source:` or pass `--source`. |
| 19 | `outside the contract xless supports` | The app's `tauri` crate or `@tauri-apps/cli` is not 2.12.x. Pin both, or wait for a newer contract. |
| 19 | `cannot find the @tauri-apps/cli version` | Commit the JS lockfile, or list `@tauri-apps/cli` in `package.json`. |
| 19 | `is not inside a git repository`, `is a git submodule` | Point `source:` into a git checkout; vendor submodule files. |
| 19 | `cannot read the git checkout` | git's own error follows; run `git status` in the source. |
| 19 | `the work copy … was synced from …` | Two overlay files with the same name point at different sources. Rename one, or delete the work copy. |
| 19 | `cannot read … project.yml` | Run `tauri ios init` and commit `src-tauri/gen/apple`. |
| 19 | `project.yml script '…' is not handled` | Add `scripts: { "<name>": ignore }` if xless already covers it. |
| 19 | `unsupported project.yml key` | The project uses a feature outside the supported subset. Remove it or report it. |
| 19 | `sha256 is …, overlay pins …` | The download changed. Verify it, then update `binaryDependencies[].sha256`. |
| 12 | `[build] …` with a cargo, swift or link error | The tail of the tool's output is printed. A crate that needs a Mac-only tool is a known risk for C and C++ build scripts; check it builds with `cargo build --target aarch64-apple-ios --release` in the image. |
| 12 | `plugin … depends on remote Swift package …, which xless does not pin` | A plugin's `ios/Package.swift` needs a Swift package from the network other than SwiftRs; xless builds with pinned versions only. Report it. |
| 10 | `[config] build: dated needs App Store Connect credentials`, or an App Store Connect or network error while choosing the build number | `build: dated` needs App Store Connect credentials from `prepare` on; set them, or pass `XLESS_BUILD_NUMBER=<version>.<YYYYMMDDNN>`. |
| 10 | `[config] build '…' is invalid for a dated build of version …` | An override of a `build: dated` overlay must be `<version>.<YYYYMMDDNN>`. |
| 14 | `no PrivacyInfo.xcprivacy in the bundle` | Set `privacyManifest:` in the overlay. |
| 14, 15, 16, 17 | | As for any xless project: [troubleshooting.md](troubleshooting.md). |

If the exit code is 2, the problem is in `xless run --docker`'s own arguments or configuration (a missing secret variable, overlay or source directory).
