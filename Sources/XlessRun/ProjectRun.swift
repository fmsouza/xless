import Foundation
import XlessCore
import XlessImages

/// What `xless run` is started with, besides its arguments.
public struct RunContext: Sendable {
    /// Set for a step that keeps nothing of what is typed for it: it does not offer to, and `unlock: { keep: always }` does not count.
    public static let keepsNothing = "XLESS_RUN_KEEPS_NOTHING"

    /// This process's environment.
    public var environment: [String: String]
    /// The xless that the steps run.
    public var xless: String
    /// This command again, for a run that starts anew inside `xless session`.
    public var again: [String]
    /// xless's share directory.
    public var share: String
    /// The part of the images' tags that names this xless (`xless:<version>-<arch>`): the release its share records, or the
    /// commit of a checkout (`ImageName.tag(ofShare:)`).
    public var version: String {
        get throws { try ImageName.cachedTag(ofShare: URL(fileURLWithPath: share)) }
    }
    /// `1`: in the images; `0`: natively; `auto`: in the images, unless an SDK is installed natively.
    public var useDocker: String
    /// The session this run is in (XLESS_SESSION): for the steps that read the store, and for nothing else.
    public var session: String?
    /// This is the start inside `xless session`.
    public var unlocked: Bool
    /// Every place in this system where secrets of this user may be (`RunContext.secretPlaces`): where a build started by Windows must
    /// find none. Asked only by such a build.
    public var secretPlaces: @Sendable () -> [String]
    /// What a native run on a Mac needs before it asks anything or builds: an Xcode (the pin's, where there is one) when it
    /// builds, and the signer when it signs.
    public var prepareMac: (@Sendable (_ pin: String?, _ builds: Bool, _ signs: Bool) throws -> Void)?
    /// What an overlay of `kind` needs to build natively, off a Mac, that the machine of `environment` lacks
    /// (`ProjectRun.missingForOverlay`); nil: nothing is looked for.
    public var overlayLacks: (@Sendable (_ kind: OverlayKind, _ environment: [String: String]) -> [String])?
    /// Whether the directory store (XLESS_XCODES) that a run prepares a pack into tells names apart by case, asked on the host
    /// (`PackStore.distinguishesCase`) before the setup container would refuse it as /xcodes; nil: it is not asked.
    public var storeDistinguishesCase: (@Sendable (URL) throws -> Bool)?

    public init(environment: [String: String], xless: String, again: [String], share: String, useDocker: String, session: String?, unlocked: Bool,
                secretPlaces: @escaping @Sendable () -> [String] = { [] },
                prepareMac: (@Sendable (_ pin: String?, _ builds: Bool, _ signs: Bool) throws -> Void)? = nil,
                overlayLacks: (@Sendable (_ kind: OverlayKind, _ environment: [String: String]) -> [String])? = nil,
                storeDistinguishesCase: (@Sendable (URL) throws -> Bool)? = nil) {
        self.environment = environment
        self.xless = xless
        self.again = again
        self.share = share
        self.useDocker = useDocker
        self.session = session
        self.unlocked = unlocked
        self.secretPlaces = secretPlaces
        self.prepareMac = prepareMac
        self.overlayLacks = overlayLacks
        self.storeDistinguishesCase = storeDistinguishesCase
    }
}

extension RunContext {
    /// Every place in this system where secrets of this user may be, for a build started by Windows to find none of (`WSLBuildCheck`),
    /// for this environment and for the user's home alone (`wsl.exe --exec` sets no XDG_*): the vault (`vault` of an environment),
    /// testflight.env, pass's store, the files of a Secret Service keyring (GNOME Keyring's, KWallet's), and config.yml when it names
    /// another backend than the vault, or cannot be read (a helper keeps secrets where it does).
    public static func secretPlaces(environment: [String: String], vault: ([String: String]) -> String) -> [String] {
        secretPlaces(environment: environment, homes: [WSLBuildCheck.passwdHome()].compactMap { $0 }, vault: vault)
    }

    static func secretPlaces(environment: [String: String], homes: [String], vault: ([String: String]) -> String) -> [String] {
        func absolute(_ path: String?) -> String? { path.flatMap { $0.hasPrefix("/") ? $0 : nil } }
        let alone = ([environment["HOME"]] + homes).compactMap(absolute).map { ["HOME": $0] }
        var out: [String] = []
        for each in [environment] + alone {
            let home = absolute(each["HOME"]) ?? NSHomeDirectory()
            let data = absolute(each["XDG_DATA_HOME"]) ?? "\(home)/.local/share"
            var places = [vault(each), ProjectRun.environmentFile(each), "\(home)/.password-store", "\(data)/keyrings", "\(data)/kwalletd"]
            if let pass = absolute(each["PASSWORD_STORE_DIR"]) { places.append(pass) }
            if (try? UserConfig.secretsBackend(env: each)) != .vault { places.append(UserConfig.file(env: each).path) }
            for place in places where !out.contains(place) { out.append(place) }
        }
        return out
    }
}

/// A run of a project: its build, signature and upload.
///
/// The app's build runs third-party code (npm scripts, build.rs, proc-macros, CocoaPods, Xcode build phases), so an overlay's
/// never runs next to a secret. Three steps, each its own container (or process, natively):
///   1. xless next-build            with the App Store Connect key only: the next dated build number (read-only).
///   2. xless ship --to finalize    WITHOUT any secret mount or variable: prepare, build, assets, finalize.
///   3. xless ship --from sign      with the secrets: sign, package, upload (no build code runs here).
/// The secrets a step needs are required only when that step runs. A project directory is one `xless ship`, with the secrets
/// unless it stops before sign; natively on a Mac it is steps 2 and 3. In containers every one has the Xcode's pack, read-only
/// (`RunPack`). docs/signing-and-testflight.md has the rest.
public final class ProjectRun {
    let host: any RunHost
    let context: RunContext
    let arguments: [String]
    let cleanup: RunCleanup
    let files: RunFiles

    var request = RunRequest(target: .project("."))
    var environment: [String: String]
    /// Where the settings of `environment` may come from, for the messages.
    let environmentFile: String
    /// The names `environmentFile` set.
    var fromEnvironmentFile: Set<String> = []
    var dryRun = false
    /// What the build leaves running is this run's to end (`endBuild`).
    var endsOrphans = false
    var docker = false
    var xself: String
    var secrets = RunSecrets()
    var lock: WorkCopyLock?

    // in containers
    var dockerCLI = ["docker"]
    var dockerRun: [String] = []
    /// What every container of the run is labelled with: the clean-up removes them by it.
    var runLabel = ""
    var architecture = ""
    /// The host folders that the build container (step 2) mounts: no secret may be inside one.
    var buildMounts: [String] = []

    var xcodePin: String?
    var pinFile = ""
    /// What `pinFile` held when the run began.
    private var pinned = Data()

    public init(_ arguments: [String], context: RunContext, host: any RunHost) {
        self.arguments = arguments
        self.context = context
        self.host = host
        cleanup = RunCleanup(host)
        environment = context.environment
        for name in ["XLESS_RUN_UNLOCKED", "XLESS_RUN_AS_SCRIPT", ChildProcess.session] { environment[name] = nil }
        environment["XLESS_USE_DOCKER"] = context.useDocker
        environment["XLESS_SHARE"] = context.share
        environment["XLESS_SELF"] = context.xless
        xself = context.xless
        let home = environment["HOME"] ?? NSHomeDirectory()
        files = RunFiles(host: host, home: home)
        environmentFile = Self.environmentFile(context.environment)
    }

    /// $XLESS_TESTFLIGHT_ENV, else ~/.config/xless/testflight.env.
    public static func environmentFile(_ environment: [String: String]) -> String {
        value(of: "XLESS_TESTFLIGHT_ENV", in: environment) ?? "\(environment["HOME"] ?? NSHomeDirectory())/.config/xless/testflight.env"
    }

    /// Runs it, to its exit code: xless's (2 for a usage or configuration error of the run itself).
    public func run() throws -> Int32 {
        let code: Int32
        do {
            try host.onStop { [cleanup] code in cleanup.stop(code) }
            code = try start()
        } catch let stop as RunStop {
            if let message = stop.message { host.say(message) }
            code = stop.code
        } catch {
            cleanup.finish()
            throw error
        }
        cleanup.finish()
        return code
    }

    private func start() throws -> Int32 {
        request = try RunRequest.parse(arguments)
        if request.startedByWindows { return try startedByWindows() }
        switch request.target {
        case .project(let given):
            guard files.isFile("\(given)/xless.yml") else { throw RunStop.usage("\(given)/xless.yml not found (is '\(given)' an xless project?)") }
            let project = files.absolute(given)
            pinFile = "\(project)/xless.yml"
            try readEnvironmentFile()
            return try run(project: project, top: try readTop())
        case .overlay(let given):
            let path = files.expanded(given) // e.g. `make testflight CONFIG=~/…` under zsh
            guard files.isFile(path) else { throw RunStop.usage("overlay \(path) not found") }
            pinFile = files.absolute(path)
            try readEnvironmentFile()
            return try run(overlay: pinFile, top: try readTop())
        }
    }

    // MARK: - The environment and the configuration

    /// testflight.env: data, never run. What it names wins over the environment.
    private func readEnvironmentFile() throws {
        if files.isFile(environmentFile) {
            let text: String
            do { text = try String(contentsOfFile: environmentFile, encoding: .utf8) } catch { throw RunStop.usage("cannot read \(environmentFile)") }
            do {
                for (name, value) in try EnvFile.parse(text, environment: environment) where name != ChildProcess.session {
                    environment[name] = value
                    fromEnvironmentFile.insert(name)
                }
            } catch let problem as EnvFile.Problem {
                throw RunStop.usage("\(environmentFile), line \(problem.line) \(problem.what): the file is read as NAME=value lines, and nothing in it is run")
            }
            // Once per run: not again in its start inside a session.
            if !context.unlocked {
                host.say("note: \(environmentFile) still works, but xless.yml (teamID) and the secret store hold all of it now: move it with `xless secrets import-env`")
            }
        }
        xself = setting("XLESS_SELF") ?? "xless"
        dryRun = request.dryRun || environment["XLESS_TESTFLIGHT_DRY_RUN"] == "1"
    }

    /// The value of a variable that is set to something.
    func setting(_ name: String) -> String? { value(of: name, in: environment) }

    private func readTop() throws -> RunTop {
        let top: RunTop
        do {
            pinned = try Data(contentsOf: URL(fileURLWithPath: pinFile))
            guard let text = String(data: pinned, encoding: .utf8) else { throw RunStop.usage("\(pinFile) is not UTF-8 text") }
            top = try RunTop(yaml: text)
        } catch let stop as RunStop { throw stop } catch {
            throw XlessError(.config, "\(pinFile) is not valid YAML: \(error)", fix: "fix it (docs/xless-yml.md)")
        }
        xcodePin = top["xcode"]
        if let pin = xcodePin {
            if RunText.xcodeTag(pin) == nil { throw RunStop.usage("xcode: '\(pin)' in \(pinFile) is not an Xcode version (e.g. xcode: \"26.2\")") }
        }
        return top
    }

    /// Where it runs: in the images, or natively.
    func chooseDocker() throws {
        switch environment["XLESS_USE_DOCKER"].flatMap({ $0.isEmpty ? nil : $0 }) ?? "auto" {
        case "1": docker = true
        case "0": docker = false
        case "auto":
            // Natively when this machine has the Xcode (`XcodeEnvironment`: a pack, or a native install of before them). A
            // pack that is there but cannot be used (stale, of another pin, broken) sends the run to the images, and says so.
            var env = environment
            if let pin = xcodePin { env[XcodeEnvironment.pinVariable] = pin }
            var meta: URL?
            do { meta = try XcodeEnvironment.lookup(env: env)?.meta } catch {
                host.say("==> note: \(error); so this run is in the images (docker)")
            }
            docker = !(meta.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) || !has(xself)
        default: throw RunStop.usage("XLESS_USE_DOCKER must be 0, 1 or unset")
        }
    }

    /// The docker of the run, as every xless command chooses it (`DockerContext`): before anything of docker is used, once the
    /// secrets are known (`findSecrets`), which its environment leaves out.
    func chooseDockerContext() throws {
        let given = DockerContext.setting(environment: environment, file: nil).map {
            DockerContext.Setting(name: $0.name, source: fromEnvironmentFile.contains(DockerContext.variable) ? environmentFile : $0.source)
        }
        let listing = ask(["docker"] + DockerContext.listing, quiet: true, without: [DockerContext.variable])
        do {
            let chosen = try DockerContext.choose(given, contexts: listing.code == 0 ? DockerContext.listed(listing.output) : nil,
                                                  host: environment[DockerContext.hostVariable])
            dockerCLI = ["docker"] + DockerContext.arguments(chosen)
            // A chosen context is the docker: its calls go without a DOCKER_HOST, as a script's do (`HostDocker.environment`).
            if chosen != nil { environment[DockerContext.hostVariable] = nil }
        } catch { throw RunStop.usage("\(error.cause); \(error.fix)") }
    }

    func has(_ program: String) -> Bool { host.program(program, path: environment["PATH"]) != nil }

    // MARK: - Processes

    /// What a step sees of the environment: nothing secret, unless it is the one that uses it.
    enum Sees {
        case nothing
        /// The two IDs of the App Store Connect key, for `docker run -e NAME`.
        case identifiers
        case everything
    }

    /// The variables that hold a secret, or the path of one: xless's own, and the passwords the configuration names.
    var secretVariables: [String] {
        SecretEnvironment.names + secrets.demoNames.flatMap { name in
            let base = name.prefix { $0 != "@" }
            return [name, "\(name)_FILE", "\(base)", "\(base)_FILE"]
        }
    }

    func environment(_ sees: Sees, told: Bool = false) -> [String: String] {
        var out = environment
        // Natively, the stage commands read the Xcode of the project's pin (`XcodeEnvironment`).
        if !docker, let pin = xcodePin { out[XcodeEnvironment.pinVariable] = pin }
        if sees != .everything {
            for name in secretVariables where sees != .identifiers || !["ASC_KEY_ID", "ASC_ISSUER_ID"].contains(name) { out[name] = nil }
        }
        if told { out[ChildProcess.session] = context.session }
        return out
    }

    /// Asks a program something: its exit code and what it printed. Not a step of the run.
    func ask(_ words: [String], quiet: Bool = false, confined: Bool = false, without: [String] = []) -> (code: Int32, output: String) {
        let environment = environment(.nothing).filter { !without.contains($0.key) }
        guard let started = try? cleanup.start(RunStep(words, environment: environment, output: .captured, quiet: quiet, confined: confined)) else { return (127, "") }
        let answer = host.finish(started)
        cleanup.change { $0.job = nil }
        return answer
    }

    /// A step: to its exit code, and what it printed when that is `captured` or `both`. A dry run prints it instead.
    @discardableResult
    func step(_ words: [String], _ sees: Sees, told: Bool = false, directory: String? = nil, output: RunStep.Output = .shown, shown: [String]? = nil,
              adding: [String: String] = [:], without: [String] = [], confined: Bool = false) -> (code: Int32, output: String) {
        if dryRun {
            host.show(RunText.commandLine(shown ?? words))
            return (0, "")
        }
        // (what is added is the run's own: a name in `without` that the environment had does not take it away)
        let environment = environment(sees, told: told).filter { !without.contains($0.key) }.merging(adding) { $1 }
        let step = RunStep(words, environment: environment, directory: directory, output: output, confined: confined)
        let started: StartedStep
        do { started = try cleanup.start(step) } catch {
            host.say("testflight: cannot run \(words[0]): \(error)")
            return (127, "")
        }
        lock?.note(job: started.pid)
        let result = host.finish(started)
        cleanup.change { $0.job = nil }
        return result
    }

    func finished(_ code: Int32) -> Int32 {
        host.say(code == 0 ? "==> TestFlight delivery finished" : "==> xless exited with code \(code)")
        return code
    }

    func require(_ code: Int32, _ what: String = "") throws {
        if code != 0 { throw RunStop(code: code, message: "==> xless exited with code \(code)\(what)") }
    }

    /// Takes the lock of the work copy. In containers they carry its name, for the run that takes over if this one is killed.
    func holdWorkCopy(_ key: String) throws {
        if docker { dockerRun += ["--label", "xless.work=\(WorkCopyLock.hash(of: key))"] }
        guard !dryRun else { return }
        lock = try WorkCopyLock(key, home: files.home, docker: docker ? (dockerCLI, environment(.nothing)) : nil, host: host, cleanup: cleanup)
    }

    // MARK: - Containers

    func prepareDocker() throws {
        guard has("docker") else { throw RunStop.usage("docker is not installed (and no native xless is on PATH)") }
        try chooseDockerContext()
        architecture = host.architecture
        // --pull=never: an image is one of this machine (chooseImages says which is missing), never a registry's.
        // --init: an init process forwards the stop signal docker run proxies to xless (which, as PID 1, would ignore it).
        // The label lets the clean-up find this run's containers.
        let label = "xless.run=\(host.processID).\(Int(host.now.timeIntervalSince1970))"
        runLabel = label
        // (`chooseImages` adds the pack's arguments: every container of the run has it, read-only)
        dockerRun = dockerCLI + ["run", "--rm", "--pull=never", "--init", "--label", label]
        if !dryRun {
            let cli = dockerCLI, environment = environment(.nothing)
            cleanup.change { $0.containers = (cli, environment, label) }
        }
    }

    /// Where the overlay, or the project, is on this machine, for a container that uploads: the command it prints after that
    /// names it.
    func origin(_ path: String) -> [String] { ["-e", "XLESS_PROJECT_ORIGIN=\(path)"] }

    // MARK: - A project directory

    /// One `xless ship`. Secrets are mounted, and xless scrubs them from the environment of the tools it runs, but the files stay
    /// readable to package code (SwiftPM plugins and macros) built in the same container. In containers, with an image of the
    /// project's own (`image:`, XLESS_IMAGE), it is two: the build in that one without a secret, the rest in xless's own. Natively on a
    /// Mac and in WSL it is two as well: the build has no secret in any of its processes. In WSL nothing is unlocked before it has ended,
    /// either (`unlockStore`).
    private func run(project: String, top: RunTop) throws -> Int32 {
        var span = try RunSpan.project(request)
        try chooseDocker()
        if request.simulator {
            guard host.isMac, !docker else { throw RunStop.usage("--destination simulator needs --config <overlay.yml> (a React Native app), or a Mac with Xcode, natively") }
            span = try RunSpan.overlay(request)
            span.extra = request.rest + ["--destination", "simulator"]
        }
        let signs = span.to >= .sign
        if !docker, host.isMac, !dryRun {
            let stages = try RunSpan.overlay(request)
            try context.prepareMac?(xcodePin, stages.from <= .finalize, stages.from <= .sign && signs)
        }
        if docker, kindOfConfiguration() == .typeSymbolicLink {
            throw RunStop.usage("\(pinFile) is a link, and the containers get the xless.yml of a project as a file of its own: put the file itself there")
        }
        try findSecrets(RunSecrets.Needs(next: false, signs: signs, uploads: span.to >= .upload), top: top)
        if setting("XLESS_BUILD_NUMBER") == nil { environment["XLESS_BUILD_NUMBER"] = "\(Int(host.now.timeIntervalSince1970) / 60)" }
        var images = RunImages.none, split = span
        let work = ["--mount", RunText.bind(project, "/work")]
        if docker {
            try prepareDocker()
            try mountFiles(platform: .ios)
            split = try RunSpan.overlay(request)
            // (the project is the one writable mount of its containers)
            try refuseWritableReach(in: work)
            images = try chooseImages(top, builds: split.from <= .finalize, other: signs)
            if images.areTwo { try refuseSecretsInBuild(project) }
        } else { try unlockStore(builds: RunSpan.overlay(request).from <= .finalize) }

        try holdWorkCopy(host.realPath(project) ?? project) // the project is its own work copy
        host.say("==> TestFlight: build number " + (span.buildNumberGiven ? "from --build-number" : environment["XLESS_BUILD_NUMBER"] ?? ""))
        var code: Int32 = 0
        let noStore = ["XLESS_NO_SECRET_STORE": "1"]
        if docker {
            if images.areTwo { buildMounts = [try files.real(project)] }
            let configuration = try keepConfiguration(of: project, images)
            try materialize()
            let run = dockerRun + work + configuration, number = ["-e", "XLESS_BUILD_NUMBER"], platform = ["--platform", "ios"]
            let given = secrets.api + secrets.sign + storeMounts("sign") + origin(project)
            if images.areTwo {
                func stages(_ from: RunStage, _ to: RunStage) -> [String] { ["--from", from.name, "--to", to.name] + split.extra }
                if split.from <= .finalize {
                    code = step(run + ["-w", "/work"] + number + [images.build.reference, "xless", "ship"] + platform + stages(split.from, min(split.to, .finalize)), .nothing).code
                    // (docker mounts over what a link names, in the container with the secrets)
                    if code == 0, signs, !dryRun, kindOfConfiguration() != .typeRegular {
                        throw RunStop.usage("\(pinFile) is not a file any more: the build replaced it, so nothing is signed. Look at what did that before you run this project again")
                    }
                    sayChangedConfiguration()
                }
                // in no directory that the build can write, and so with none of its files as a tool's configuration
                if code == 0, signs {
                    code = step(run + given + ["-w", "/"] + number + [images.secrets.reference, "xless", "ship", "--project", "/work"] + platform + stages(max(split.from, .sign), split.to), .identifiers).code
                }
            } else {
                code = step(run + given + ["-w", "/work"] + number + [images.secrets.reference, "xless", "ship"] + platform + span.extra, signs ? .identifiers : .nothing).code
                if !configuration.isEmpty { sayChangedConfiguration() }
            }
        } else if signs {
            var words = [xself, "ship", "--platform", "ios"] + span.extra, directory = project
            let stages = try RunSpan.overlay(request)
            if host.splitsNative, stages.from <= .finalize {
                let expected = [RunConfiguration.option, RunConfiguration.digest(pinned)]
                code = step([xself, "ship", "--platform", "ios", "--from", stages.from.name, "--to", "finalize"] + expected + stages.extra, .nothing, directory: project, adding: noStore, confined: true).code
                try endBuild(goesOn: code == 0)
                if code == 0, !dryRun, !configurationIsWhatItWas {
                    throw RunStop.usage("\(pinFile) is not what it was when this run began, so nothing is signed. Look at what changed it, then run this project again")
                }
                // in no directory that the build can write
                words = [xself, "ship", "--project", project, "--platform", "ios", "--from", "sign", "--to", stages.to.name] + expected + stages.extra
                directory = "/"
            }
            if code == 0 { code = step(words, .everything, told: true, directory: directory).code }
        } else {
            code = step([xself, "ship", "--platform", "ios"] + span.extra, .nothing, directory: project, adding: noStore, confined: true).code
            try endBuild(goesOn: false)
        }
        if code == 0, !signs {
            host.say("==> TestFlight: stopped after \(span.to.name) (--to), nothing delivered")
            return 0
        }
        return finished(code)
    }

    /// The variables that a build started by Windows is given (and LC_*): the system's, and xless's own that name no secret.
    static let startedByWindowsKeeps: Set<String> = ["HOME", "PATH", "USER", "LOGNAME", "SHELL", "LANG", "TERM", "TZ", "TMPDIR", "XLESS_USE_DOCKER", "XLESS_SHARE",
                                                     "XLESS_SELF", "XLESS_BUILD_NUMBER", XcodeEnvironment.pinVariable]

    /// `xless run --started-by-windows <project>`, which the Windows xless starts in its own WSL distribution (#200): before anything,
    /// every fact of that distribution is checked (`WSLBuildCheck`); then the project is built, natively, to finalize at most, with no
    /// secret, no store, no session and nothing asked. Nothing is signed while a question of `WSLDistribution.unsettled` is open. testflight.env
    /// is not read, and the xless that builds is the one the check looked at (`context.xless`: XLESS_SELF only with XLESS_RUN_AS_SCRIPT=1).
    private func startedByWindows() throws -> Int32 {
        guard case .project(let given) = request.target else { throw RunStop.usage("--started-by-windows is for a project directory, not --config") }
        guard context.useDocker == "0" else {
            throw RunStop.usage("--started-by-windows builds natively in xless's WSL distribution, not in the images (--docker, XLESS_USE_DOCKER)")
        }
        guard host.isWSL else { throw RunStop.usage("--started-by-windows is for xless's own WSL distribution, and this is not WSL") }
        guard !request.simulator, !request.dryRun else { throw RunStop.usage("--started-by-windows builds for a device, and runs: no --destination simulator, no --dry-run") }
        let span = try RunSpan.overlay(request)
        if !WSLDistribution.maySign, span.to > .finalize || span.from > .finalize {
            throw RunStop.usage("a run started by the Windows xless does not sign yet: \(WSLDistribution.unsettled.map(\.id).joined(separator: ", ")) are not settled (docs/research/wsl-builds.md)")
        }
        let problems = host.wslBuildProblems(executable: context.xless, secretPlaces: context.secretPlaces())
        guard problems.isEmpty else {
            throw RunStop(code: 2, message: "testflight: this is not xless's WSL distribution as a build started by Windows needs it, so nothing is built:\n"
                + problems.map { "  - \($0)" }.joined(separator: "\n"))
        }
        guard files.isFile("\(given)/xless.yml") else { throw RunStop.usage("\(given)/xless.yml not found (is '\(given)' an xless project?)") }
        let project = files.absolute(given)
        pinFile = "\(project)/xless.yml"
        _ = try readTop()
        if setting("XLESS_BUILD_NUMBER") == nil { environment["XLESS_BUILD_NUMBER"] = "\(Int(host.now.timeIntervalSince1970) / 60)" }
        guard host.keepOrphans() else {
            throw RunStop(code: Stage.build.exitCode, message: "testflight: what the build leaves running could not be found here (no child subreaper, or no /proc), so nothing is built")
        }
        endsOrphans = true
        try holdWorkCopy(host.realPath(project) ?? project)
        // Of the environment only what names no secret, whatever names the configuration gives its own (they are not read here).
        let without = environment(.nothing).keys.filter { !Self.startedByWindowsKeeps.contains($0) && !$0.hasPrefix("LC_") }
        let code = step([xself, "ship", "--platform", "ios", "--from", span.from.name, "--to", span.to.name] + span.extra, .nothing, directory: project,
                        adding: ["XLESS_NO_SECRET_STORE": "1"], without: without, confined: true).code
        try endBuild(goesOn: false)
        guard code == 0 else { return finished(code) }
        host.say("==> TestFlight: stopped after \(span.to.name) (--to), nothing delivered")
        return 0
    }

    /// The container that builds it without the secrets mounts the whole project.
    private func refuseSecretsInBuild(_ project: String) throws {
        let directory = try files.real(project)
        guard try !files.isBroad(directory) else {
            throw RunStop.usage("\(directory) would be mounted into the build container, and it is / or holds your home directory; keep the project in its own directory")
        }
        for (name, path) in secretFiles() where try files.file(path, isIn: directory) {
            throw RunStop.usage("\(name) (\(path)) is inside the project \(project), which is mounted into the build container; keep secrets out of it")
        }
    }
}

extension ProjectRun {
    /// The words that give a project's container its xless.yml as it was when the run began, read-only: the build's code can write
    /// everything else that is mounted, and the configuration decides what is signed for whom. It is kept in a directory of the run's
    /// own, outside of the project. (One container for all, with a project that holds that directory: there is nothing to keep apart.)
    private func keepConfiguration(of project: String, _ images: RunImages) throws -> [String] {
        func words(_ directory: String) -> [String] { ["--mount", RunText.bind("\(directory)/xless.yml", "/work/xless.yml", readOnly: true)] }
        let base = RunText.configurations(home: files.home)
        guard try !files.directory(files.nearest(base), isIn: project) else {
            guard images.areTwo else { return [] }
            throw RunStop.usage("\(base), which holds the xless.yml of this run, is inside the project \(project), which is mounted into the build container; keep the project in its own directory")
        }
        if dryRun { return words("\(base)/<run>") }
        let directory = "\(base)/\((0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined())"
        lock?.note("configuration=\(directory)")
        do {
            try cleanup.change { state in
                state.trees.append(directory)
                let file = "\(directory)/xless.yml"
                host.removeOnFault(directory, isDirectory: true)
                host.removeOnFault(file, isDirectory: false)
                try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Not Foundation's, which makes the directory open and then sets its mode.
                guard mkdir(directory, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                try pinned.write(to: URL(fileURLWithPath: file))
                // (a docker whose root is another user reads it)
                try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file)
            }
        } catch { throw RunStop.usage("cannot write this run's copy of xless.yml in \(directory): \(error.localizedDescription)") }
        return words(directory)
    }

    /// Of the project's xless.yml itself, not of what a link names; nil: it is not there.
    private func kindOfConfiguration() -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: pinFile))?[.type] as? FileAttributeType
    }

    private var configurationChanged: Bool { !dryRun && (kindOfConfiguration() != .typeRegular || !configurationIsWhatItWas) }

    /// The file itself, or what a link names.
    private var configurationIsWhatItWas: Bool {
        let file = URL(fileURLWithPath: pinFile).resolvingSymlinksInPath().path
        guard (try? FileManager.default.attributesOfItem(atPath: file))?[.type] as? FileAttributeType == .typeRegular else { return false }
        return (try? Data(contentsOf: URL(fileURLWithPath: file))) == pinned
    }

    private func sayChangedConfiguration() {
        guard configurationChanged else { return }
        host.say("==> warning: \(pinFile) is not what it was when this run began. The run keeps to what it was; look at what changed it before you run this project again")
    }
}

private func value(of name: String, in environment: [String: String]) -> String? {
    environment[name].flatMap { $0.isEmpty ? nil : $0 }
}
