import ArgumentParser
import Foundation
import XlessCore
import XlessImages
import XlessRun
import XlessSDK
import XlessVault

/// `xless run`: a project's build, sign and upload, natively (what `xless setup` installed) or, with `--docker`, in the local
/// images (`xless setup --docker`).
struct RunCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Build, sign and ship a project natively, or in the local xless images with --docker.",
        discussion: """
        Usage: xless run [--docker] [<project-dir> | --config <overlay.yml>] [options …] [-- xless ship args]

        Options, anywhere: --platform ios|macos and --destination device|simulator (with --config, \
        or natively on a Mac), --dry-run (print what would run), --allow-disk-secrets. The other arguments go to xless \
        ship, --from and --to among them.

        Without --docker, XLESS_USE_DOCKER=1 or 0 decides when it is set; else the run is native: on Linux with what xless \
        setup installed; on a Mac with the Xcode that is installed there (DEVELOPER_DIR, xcode-select or /Applications; \
        XLESS_TOOLS=xless or actool=xless,ibtool=xless: xless's own tools in place of Xcode's). Tauri, plain Cargo and React \
        Native overlays (--config) build natively on Linux where what they need is installed, as in a container of a kit's \
        image: an Xcode pack, and rustup (Cargo), Node and rustup (Tauri), or Swift Build (a part of the pack), the Xcode tool \
        shims (XLESS_SHIM_DIR), Node, Ruby, Bundler and hermesc (React Native). Elsewhere a run that builds says what is \
        missing: add --docker. On a Mac they build with the Rust, Node and Ruby that are installed there too, in a sandbox. \
        Secrets not set in the environment come from the secret store (`xless secrets`); with --docker they are written to a \
        tmpfs for the run (--allow-disk-secrets where there is none, as on macOS). \
        Example: xless run MyApp --build-number 1 --to finalize
        """)

    @Argument(parsing: .allUnrecognized, help: "--docker, a project directory or --config <overlay.yml>, then the run's options.")
    var arguments: [String] = []

    func run() throws {
        let (docker, rest) = Self.split(arguments)
        let env = ProcessInfo.processInfo.environment
        let useDocker = docker ? "1" : env["XLESS_USE_DOCKER"].flatMap { $0.isEmpty ? nil : $0 } ?? (ProjectRunner.isScript(env) ? "auto" : "0")
        try ProjectRunner.run(rest, useDocker: useDocker)
    }

    /// `--docker` taken out of the arguments before a `--` (after it, the arguments are `xless ship`'s).
    static func split(_ arguments: [String]) -> (docker: Bool, rest: [String]) {
        let end = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let head = arguments[..<end]
        return (head.contains("--docker"), head.filter { $0 != "--docker" } + arguments[end...])
    }
}

/// `xless docker`: `xless run --docker`, kept for scripts written before `xless run` (an XLESS_USE_DOCKER already set
/// still wins, as it always did).
struct DockerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "docker",
        abstract: "Build, sign and ship a project in the local xless images (the same as xless run --docker).",
        discussion: """
        Usage: xless docker [<project-dir> | --config <overlay.yml>] [options …] [-- xless ship args]

        The same as xless run --docker, which is its name now, but for an XLESS_USE_DOCKER that you set. \
        Example: xless docker MyApp --build-number 1 --to finalize
        """)

    @Argument(parsing: .allUnrecognized, help: "A project directory or --config <overlay.yml>, then the run's options.")
    var arguments: [String] = []

    func run() throws {
        let env = ProcessInfo.processInfo.environment
        if (env["XLESS_RUN_UNLOCKED"] ?? "").isEmpty { OldName.say("xless docker", now: "xless run --docker") } // once, also when it starts again
        try ProjectRunner.run(arguments, useDocker: env["XLESS_USE_DOCKER"].flatMap { $0.isEmpty ? nil : $0 } ?? "1")
    }
}

/// What `xless run` and `xless docker` do: the steps of the run as processes of their own (`XlessRun`), each with nothing secret
/// that it does not use.
enum ProjectRunner {
    /// Set by scripts/testflight.sh, kept for those who call it: the run is in the images unless an SDK is installed natively
    /// (XLESS_USE_DOCKER unset), and the steps run $XLESS_SELF, as that script's always did.
    static let asScript = "XLESS_RUN_AS_SCRIPT"

    static func isScript(_ env: [String: String]) -> Bool { env[asScript] == "1" }

    /// Runs it; ends with its exit code.
    static func run(_ arguments: [String], useDocker: String) throws {
        let env = ProcessInfo.processInfo.environment
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let share = try XlessShare.root(env: env, executable: exe)
        // It reads no secret's value, but passes some on (from its environment to the step that uses them).
        SecretScope.enter()
        let context = RunContext(environment: env, xless: isScript(env) ? env["XLESS_SELF"].flatMap { $0.isEmpty ? nil : $0 } ?? "xless" : exe.path,
                                 again: [exe.path] + PosixRunHost.arguments.dropFirst(), share: share.path, useDocker: useDocker,
                                 session: XlessSession.agent, unlocked: !(env["XLESS_RUN_UNLOCKED"] ?? "").isEmpty,
                                 secretPlaces: { RunContext.secretPlaces(environment: env) { VaultLocation.standard(env: $0).directory.path } },
                                 prepareMac: isScript(env) ? nil : MacNative.prepare,
                                 // (scripts/testflight.sh's run is as it always was: its stages say what they lack)
                                 overlayLacks: isScript(env) ? nil : overlayLacks,
                                 storeDistinguishesCase: { try PackStore.distinguishesCase($0) })
        let code = try ProjectRun(arguments, context: context, host: PosixRunHost()).run()
        if code != 0 { throw ExitCode(code) }
    }

    /// What this machine lacks for an overlay's build: what is installed (on the PATH of the run, or where the build takes it), not
    /// where it runs.
    @Sendable static func overlayLacks(_ kind: OverlayKind, _ environment: [String: String]) -> [String] {
        ProjectRun.missingForOverlay(kind: kind, env: environment) { program in
            program.hasPrefix("/") ? FileManager.default.isExecutableFile(atPath: program) ? program : nil
                : XcodeEnvironment.which(program, path: environment["PATH"])?.path
        }
    }
}
