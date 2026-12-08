import Foundation
import Testing
import XlessCore
@testable import XlessRun

@Suite struct ProjectRunTests {
    let home: RunHome
    init() throws { home = try RunHome() }

    private func containers(_ host: FakeRunHost) -> [RunStep] { host.allSteps.filter(\.isContainer) }

    /// No value, path or mount of a secret in anything a step was given.
    private func secretsIn(_ step: RunStep, _ all: [String: String]) -> [String] {
        let secret = Set(SecretEnvironment.names + ["SOME_PASSWORD", "SOME_PASSWORD_FILE", "XLESS_SESSION"])
        var found = step.environment.keys.filter(secret.contains)
        for text in step.words + Array(step.environment.values) {
            for (name, value) in all where secret.contains(name) && text.contains(value) { found.append("\(name) in \(text)") }
            if text.contains("/secrets") { found.append(text) }
        }
        return found
    }

    @Test func inContainersTheBuildIsGivenNoSecret() throws {
        let secrets = try home.files()
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: true, host: host, environment: secrets, session: "/agent") == 0)
        let steps = containers(host)
        try #require(steps.count == 3)
        #expect(secretsIn(steps[1], secrets).isEmpty)
        #expect(steps[1].line.contains("--from build --to finalize"))
        #expect(steps[0].words.contains("next-build") && steps[0].words.contains { $0.contains("asc.p8") } && !steps[0].words.contains { $0.contains("dist.pem") })
        #expect(steps[2].line.contains("--from sign --to upload") && steps[2].words.contains { $0.contains("dist.pem") })
        for step in steps {
            // by name or by path: no value is ever in the words, and docker itself has the two IDs alone
            #expect(!step.words.contains { $0.contains("KEY1") || $0.contains("issuer-1") || $0.contains("-VALUE") })
            #expect(Set(step.environment.keys).isDisjoint(with: ["XLESS_DIST_KEY", "ASC_KEY_P8", "ASC_KEY_P8_FILE", "XLESS_DEMO_PASSWORD", "SOME_PASSWORD", "XLESS_SESSION"]))
            for flag in ["--rm", "--pull=never", "--init"] { #expect(step.words.contains(flag)) }
            #expect(step.words.contains { $0.hasPrefix("xless.run=4242.") } && step.words.contains { $0.hasPrefix("xless.work=") })
            #expect(step.environment["XLESS_BUILD_NUMBER"] == (step == steps[0] ? nil : "42"))
        }
        // the app's files can be read in the containers, and no more
        #expect(steps[1].words.filter { $0.hasPrefix("type=bind") && ($0.contains("dst=/source") || $0.contains("dst=/config")) }.allSatisfy { $0.hasSuffix(",readonly") })
        #expect(!host.allSteps.contains { $0.words[0] == "sh" || $0.words[0] == "bash" })
    }

    @Test func nativelyTheBuildIsGivenNoSecretAndNoSession() throws {
        let secrets = try home.files()
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: false, host: host, environment: secrets, session: "/agent") == 0)
        let build = try #require(host.allSteps.first { $0.line.contains("--to finalize") })
        #expect(secretsIn(build, secrets).isEmpty)
        #expect(build.environment["XLESS_NO_SECRET_STORE"] == "1" && build.words[0] == "xless")
        // what is held for the session: for the steps that read the store, and nothing else
        let told = host.allSteps.filter { $0.environment["XLESS_SESSION"] == "/agent" }.map { $0.words[1] }
        #expect(told == ["tauri", "ship"])
        let sign = try #require(host.allSteps.last)
        #expect(sign.line.contains("--from sign --to upload") && sign.environment["XLESS_DIST_KEY"] == "DIST-VALUE" && sign.environment["XLESS_NO_SECRET_STORE"] == nil)
        for step in host.allSteps where !["tauri", "ship"].contains(step.words[1]) {
            #expect(Set(step.environment.keys).isDisjoint(with: SecretEnvironment.names + ["XLESS_SESSION"]), "\(step.line)")
        }
    }

    /// The stage commands it starts natively read the Xcode of the project's pin (`XcodeEnvironment`); a project with
    /// none leaves it to them (the newest), and the containers get none from the run's own environment.
    @Test func nativelyTheStagesAreGivenThePin() throws {
        try home.write("proj/xless.yml", "name: App\nxcode: \"26.2\"\n")
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project, "--to", "finalize", "--build-number", "1"], docker: false, host: host) == 0)
        let ship = try #require(host.allSteps.first { $0.words.contains("ship") })
        #expect(ship.environment[XcodeEnvironment.pinVariable] == "26.2")
        try home.write("proj/xless.yml", "name: App\n")
        let unpinned = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project, "--to", "finalize", "--build-number", "1"], docker: false, host: unpinned) == 0)
        #expect(unpinned.allSteps.allSatisfy { $0.environment[XcodeEnvironment.pinVariable] == nil })
    }

    /// Nor one that stops before it signs, which needs none.
    @Test func nativelyABuildThatStopsIsGivenNone() throws {
        var secrets = try home.files()
        secrets["SOME_PASSWORD_FILE"] = "\(home.root)/none" // (which such a run does not read)
        for arguments in [["--config", home.overlay], [home.project]] {
            let host = FakeRunHost(answer: home.answer())
            #expect(try home.run(arguments + ["--to", "finalize", "--build-number", "1"], docker: false, host: host, environment: secrets) == 0)
            let build = try #require(host.allSteps.first { $0.line.contains("--to finalize") })
            #expect(secretsIn(build, secrets).isEmpty && build.environment["XLESS_NO_SECRET_STORE"] == "1")
            let container = FakeRunHost(answer: home.answer())
            #expect(try home.run(arguments + ["--to", "finalize", "--build-number", "1"], docker: true, host: container, environment: secrets) == 0)
            for step in container.allSteps { #expect(Set(step.environment.keys).isDisjoint(with: SecretEnvironment.names), "\(step.line)") }
            let unknown = FakeRunHost(answer: home.answer { $0.words.contains("named-by") ? (10, "") : nil })
            #expect(try home.run(arguments + ["--to", "finalize", "--build-number", "1"], docker: false, host: unknown, environment: secrets) == 0)
            #expect(unknown.lines.contains { $0.contains("named-by could not tell") && $0.contains("the build step keeps the variable it is in, if any") })
        }
    }

    /// Every secret's variable, with its `_FILE` form, and a password's of the user's own name.
    @Test func theDryRunShowsThatTheBuildHasNone() throws {
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run(["--config", home.overlay, "--dry-run"], docker: false, host: host, environment: home.files()) == 0)
        let line = try #require(host.output.first { $0.hasPrefix("env ") })
        for name in SecretEnvironment.names + ["SOME_PASSWORD", "SOME_PASSWORD_FILE", "XLESS_SESSION"] { #expect(line.contains(" -u \(name) ")) }
        #expect(line.contains(" XLESS_NO_SECRET_STORE=1 xless ship "))
        #expect(!host.allSteps.contains { $0.words.contains("ship") })
        #expect(!host.output.joined().contains("-VALUE"))
    }

    @Test func aNativeRunAsksForThePassphraseOnceUpFront() throws {
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: host) == 127) // the fake session does not start
        #expect(host.became == ["xless", "session", "--if-possible", "--purpose", "xless run", "--reason", "reading ASC_KEY_P8, ASC_KEY_ID, ASC_ISSUER_ID, XLESS_DIST_KEY", "--", "/x/xless", "run", home.project])
        #expect(host.becameWith["XLESS_RUN_UNLOCKED"] == "1")
        for (session, unlocked) in [(nil, true), ("/agent", false)] as [(String?, Bool)] {
            let inside = FakeRunHost(answer: home.answer())
            #expect(try home.run([home.project], docker: false, host: inside, session: session, unlocked: unlocked) == 0)
            #expect(inside.became == nil)
            let ship = try #require(inside.allSteps.last)
            #expect(ship.words == ["xless", "ship", "--platform", "ios"] && ship.directory == home.project && ship.environment["XLESS_SESSION"] == session)
            #expect(ship.environment["XLESS_RUN_UNLOCKED"] == nil)
        }
    }

    /// On a Mac the build has no secret in any process of its own, as in containers.
    @Test func nativelyOnAMacTheBuildAndTheSignatureAreTwo() throws {
        let secrets = try home.files()
        let host = FakeRunHost(isMac: true, answer: home.answer())
        #expect(try home.run([home.project, "--build-number", "7"], docker: false, host: host, environment: secrets, session: "/agent") == 0)
        let ships = host.allSteps.filter { $0.words.contains("ship") }
        try #require(ships.count == 2)
        // each stops where it reads another xless.yml than the run has
        let expected = ["--expect-config", RunText.sha256(try String(contentsOfFile: "\(home.project)/xless.yml", encoding: .utf8))]
        #expect(ships[0].words == ["xless", "ship", "--platform", "ios", "--from", "build", "--to", "finalize"] + expected + ["--build-number", "7"])
        #expect(secretsIn(ships[0], secrets).isEmpty && ships[0].environment["XLESS_NO_SECRET_STORE"] == "1" && ships[0].directory == home.project)
        #expect(ships[1].words == ["xless", "ship", "--project", home.project, "--platform", "ios", "--from", "sign", "--to", "upload"] + expected + ["--build-number", "7"])
        #expect(ships[1].directory == "/" && ships[1].environment["XLESS_DIST_KEY"] == "DIST-VALUE" && ships[1].environment["XLESS_SESSION"] == "/agent")
        #expect(ships[1].environment["XLESS_NO_SECRET_STORE"] == nil)
        // without a build, or without a signature, it is one
        for (arguments, words) in [(["--from", "package"], ["xless", "ship", "--platform", "ios", "--from", "package"]), (["--to", "finalize"], ["xless", "ship", "--platform", "ios", "--to", "finalize"])] {
            let one = FakeRunHost(isMac: true, answer: home.answer())
            #expect(try home.run([home.project] + arguments, docker: false, host: one, environment: secrets, session: "/agent") == 0)
            #expect(one.allSteps.filter { $0.words.contains("ship") }.map(\.words) == [words])
        }
        // a build that fails is the end of it
        let failing = FakeRunHost(isMac: true, answer: home.answer { $0.words.contains("ship") ? (12, "") : nil })
        #expect(try home.run([home.project], docker: false, host: failing, environment: secrets, session: "/agent") == 12)
        #expect(failing.allSteps.filter { $0.words.contains("ship") }.count == 1)
    }

    @Test func onAMacAConfigurationThatTheBuildChangedIsNotSigned() throws {
        for change in ["written", "link to another", "pipe", "gone"] {
            let home = try RunHome(), file = "\(home.project)/xless.yml"
            let host = FakeRunHost(isMac: true, answer: home.answer { step in
                if step.words.contains("finalize") {
                    let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
                    if change != "written" { try? FileManager.default.removeItem(atPath: file) }
                    if change == "pipe" {
                        mkfifo(file, 0o600)
                    } else if change == "link to another" {
                        try? (text + "bundleID: app.other\n").write(toFile: file + ".other", atomically: true, encoding: .utf8)
                        try? FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: file + ".other")
                    } else if change == "written" { try? (text + "bundleID: app.other\n").write(toFile: file, atomically: true, encoding: .utf8) }
                }
                return nil
            })
            #expect(try home.run([home.project], docker: false, host: host, environment: home.files(), session: "/agent") == 2)
            #expect(host.allSteps.filter { $0.words.contains("ship") }.count == 1)
            #expect(host.lines.contains { $0.contains("xless.yml is not what it was when this run began, so nothing is signed") })
        }
    }

    /// In WSL too, where code of the build may become root: nothing is unlocked, and no session is started, before it has ended.
    @Test func nativelyInWSLTheBuildAndTheSignatureAreTwo() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run([home.project, "--build-number", "7"], docker: false, host: host) == 0)
        #expect(host.became == nil)
        #expect(host.lines.contains("note: in WSL this run unlocks nothing before the project's code is built: the passphrase is asked after that"))
        let expected = ["--expect-config", RunText.sha256(try String(contentsOfFile: "\(home.project)/xless.yml", encoding: .utf8))]
        let names = host.allSteps.map { $0.words.prefix(3).joined(separator: " ") }
        #expect(names.filter { $0 != "xless secrets named-by" } == ["xless auth status", "xless secrets materialize", "xless ship --platform", "xless ship --project"], "\(names)")
        // what the build leaves is this run's to find, from before anything of the project's is run, and is ended before the signature
        let ship = names.firstIndex(of: "xless ship --platform") ?? 0
        #expect(host.orphanLog == ["keep after \(ship - 2)", "end after \(ship + 1)"], "\(host.orphanLog)")
        #expect(host.allSteps.first { $0.words.contains("materialize") }?.words.contains("--check") == true) // the names alone
        let ships = host.allSteps.filter { $0.words.contains("ship") }
        try #require(ships.count == 2)
        #expect(ships[0].words == ["xless", "ship", "--platform", "ios", "--from", "build", "--to", "finalize"] + expected + ["--build-number", "7"])
        #expect(ships[0].environment["XLESS_NO_SECRET_STORE"] == "1" && ships[0].directory == home.project && ships[0].confined)
        #expect(ships[1].words == ["xless", "ship", "--project", home.project, "--platform", "ios", "--from", "sign", "--to", "upload"] + expected + ["--build-number", "7"])
        #expect(ships[1].environment["XLESS_NO_SECRET_STORE"] == nil && ships[1].directory == "/" && !ships[1].confined) // (its credential helper may be Windows')
        // a secret given in the environment is the second's alone
        let secrets = try home.files(), given = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: given, environment: secrets) == 0)
        let two = given.allSteps.filter { $0.words.contains("ship") }
        try #require(two.count == 2)
        #expect(secretsIn(two[0], secrets).isEmpty && two[1].environment["XLESS_DIST_KEY"] == "DIST-VALUE")
        #expect(!given.lines.contains { $0.contains("in WSL") }) // nothing is asked
        #expect(given.orphanLog.count == 2)
    }

    /// `xless run --started-by-windows`, which the Windows xless starts in its WSL distribution (#200): it builds, with nothing secret,
    /// after every fact of the distribution has been checked, and signs nothing while a question is open.
    @Test func startedByWindowsBuildsOnlyWithNothingSecret() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run(["--started-by-windows", home.project, "--to", "finalize", "--build-number", "7"], docker: false, host: host, environment: home.files()) == 0)
        let words = host.allSteps.map(\.words)
        try #require(words.count == 1, "\(words)")
        #expect(words[0] == ["xless", "ship", "--platform", "ios", "--from", "build", "--to", "finalize", "--build-number", "7"])
        #expect(host.allSteps[0].confined && host.allSteps[0].environment["XLESS_NO_SECRET_STORE"] == "1" && host.allSteps[0].directory == home.project)
        #expect(secretsIn(host.allSteps[0], try home.files()).isEmpty)
        #expect(Set(host.allSteps[0].environment.keys) == ["HOME", "PATH", "XLESS_USE_DOCKER", "XLESS_SHARE", "XLESS_SELF", "XLESS_BUILD_NUMBER", "XLESS_NO_SECRET_STORE"])
        #expect(host.became == nil && host.orphanLog == ["keep after 0", "end after 1"])
        #expect(host.checked == [["xless", home.store]])
        #expect(host.lines.contains("==> TestFlight: stopped after finalize (--to), nothing delivered"))
        // XLESS_NO_SECRET_STORE given to the run is the run's own, never another value
        let preset = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run(["--started-by-windows", home.project, "--to", "finalize"], docker: false, host: preset, environment: ["XLESS_NO_SECRET_STORE": "0"]) == 0)
        #expect(preset.allSteps.map { $0.environment["XLESS_NO_SECRET_STORE"] } == ["1"])
        // where it stops before, and where it starts, it says so
        let earlier = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run(["--started-by-windows", home.project, "--from", "prepare", "--to=build"], docker: false, host: earlier) == 0)
        #expect(earlier.allSteps.map(\.words) == [["xless", "ship", "--platform", "ios", "--from", "prepare", "--to", "build"]])
        // a build that fails is its code
        let fails = FakeRunHost(isWSL: true, answer: home.answer { $0.words.contains("ship") ? (12, "") : nil })
        #expect(try home.run(["--started-by-windows", home.project, "--to", "finalize"], docker: false, host: fails) == 12)
        #expect(fails.orphanLog.count == 2)
    }

    @Test func startedByWindowsNeverSignsWhileAQuestionIsOpen() throws {
        #expect(!WSLDistribution.maySign)
        for rest in [[], ["--to", "sign"], ["--to=upload"], ["--to", "package"], ["--from", "sign"], ["--from=upload", "--to", "upload"], ["--from", "package", "--to", "package"]] {
            let host = FakeRunHost(isWSL: true, answer: home.answer())
            #expect(try home.run(["--started-by-windows", home.project] + rest, docker: false, host: host) == 2, "\(rest)")
            #expect(host.lines.contains { $0.contains("does not sign yet: drives-over-vsock, crash-dump, tty-with-piped-stdin, runners are not settled") }, "\(rest): \(host.lines)")
            #expect(host.allSteps.isEmpty && host.checked.isEmpty && host.orphanLog.isEmpty, "\(rest)")
        }
    }

    @Test func startedByWindowsRefusesAFailedFactBeforeAnything() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        host.wslBuildProblems = ["interop is on", "/mnt/c is mounted"]
        #expect(try home.run(["--started-by-windows", home.project, "--to", "finalize"], docker: false, host: host) == 2)
        let said = host.lines.joined(separator: "\n")
        #expect(said.contains("nothing is built") && said.contains("\n  - interop is on\n  - /mnt/c is mounted"), "\(said)")
        #expect(host.allSteps.isEmpty && host.orphanLog.isEmpty)
    }

    @Test func startedByWindowsIsForWSLNativeProjectsOnly() throws {
        let cases: [(String, [String], Bool, Bool, [String: String])] = [
            ("not WSL", [home.project], false, false, [:]),
            ("--docker", [home.project], true, true, [:]),
            ("--config", ["--config", home.overlay], true, false, [:]),
            ("simulator", [home.project, "--destination", "simulator"], true, false, [:]),
            ("dry run", [home.project, "--dry-run"], true, false, [:]),
            ("not a project", [home.root], true, false, [:]),
        ]
        for (what, arguments, isWSL, docker, environment) in cases {
            let host = FakeRunHost(isWSL: isWSL, answer: home.answer())
            #expect(try home.run(["--started-by-windows"] + arguments + ["--to", "finalize"], docker: docker, host: host, environment: environment) == 2, "\(what)")
            #expect(host.lines.contains { $0.hasPrefix("testflight: ") }, "\(what)")
            #expect(host.allSteps.isEmpty && host.orphanLog.isEmpty, "\(what)")
        }
    }

    @Test func inWSLWhatABuildLeavesIsEndedOrNothingIsSigned() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        host.orphans = ["node", "e\u{1B}[2Jvil"]
        #expect(try home.run([home.project], docker: false, host: host) == 0)
        #expect(host.lines.contains("note: ended what the build left running: node, e?[2Jvil"))
        for target in [[home.project], ["--config", home.overlay], ["--config", home.overlay, "--platform", "macos"]] {
            let stays = FakeRunHost(isWSL: true, answer: home.answer())
            stays.stayingOrphans = ["stuck"]
            #expect(try home.run(target, docker: false, host: stays) == 12, "\(target)")
            #expect(!stays.allSteps.contains { $0.line.contains("--from sign") })
            #expect(stays.lines.contains { $0.contains("stuck") && $0.contains("cannot be ended, so nothing is signed or asked") && $0.contains("--from sign") })
            // where nothing follows, it is said
            let alone = FakeRunHost(isWSL: true, answer: home.answer())
            alone.stayingOrphans = ["stuck"]
            #expect(try home.run(target + ["--to", "finalize"], docker: false, host: alone) == 0)
            #expect(alone.lines.contains { $0.contains("stuck") && $0.contains("note: ") } && alone.orphanLog.count == 2)
            // also after a build that failed
            let failed = FakeRunHost(isWSL: true, answer: home.answer { $0.line.contains("--to finalize") ? (9, "") : nil })
            failed.orphans = ["node"]
            #expect(try home.run(target, docker: false, host: failed) == 9 && failed.orphanLog.count == 2 && failed.lines.contains { $0.contains("left running: node") })
            // whose code it is, whatever stays
            failed.stayingOrphans = ["stuck"]
            #expect(try home.run(target, docker: false, host: failed) == 9 && failed.lines.contains { $0.contains("note: ") && $0.contains("cannot be ended: stuck") })
            // nothing is built when it could not be found
            let cannot = FakeRunHost(isWSL: true, answer: home.answer())
            cannot.keepsOrphans = false
            #expect(try home.run(target, docker: false, host: cannot) == 12 && !cannot.allSteps.contains { $0.words.contains("ship") })
        }
        // only there: neither elsewhere, nor in containers, nor for a run that builds nothing, nor in a dry run
        for other in [FakeRunHost(answer: home.answer()), FakeRunHost(isMac: true, answer: home.answer())] {
            _ = try home.run([home.project], docker: false, host: other, unlocked: true)
            #expect(other.orphanLog.isEmpty && !other.allSteps.contains { $0.words.contains("status") })
        }
        let container = FakeRunHost(isWSL: true, answer: home.answer()), later = FakeRunHost(isWSL: true, answer: home.answer()), dry = FakeRunHost(isWSL: true, answer: home.answer())
        for host in [container, later, dry] { host.windowsInReach = WindowsReach(interop: true) }
        #expect(try home.run([home.project], docker: true, host: container, session: "/agent") == 0)
        #expect(try home.run([home.project, "--from", "sign"], docker: false, host: later, unlocked: true) == 0)
        #expect(try home.run([home.project, "--dry-run"], docker: false, host: dry) == 0)
        for host in [container, later, dry] { #expect(host.orphanLog.isEmpty && !host.lines.contains { $0.contains("Windows") }) }
    }

    @Test func inWSLItSaysThatWindowsIsInReach() throws {
        for target in [[home.project], [home.project, "--to", "finalize"], ["--config", home.overlay]] {
            let host = FakeRunHost(isWSL: true, answer: home.answer())
            host.windowsInReach = WindowsReach(interop: true, drives: ["/mnt/c"])
            #expect(try home.run(target, docker: false, host: host) == 0)
            #expect(host.lines.filter { $0 == host.windowsInReach.note } .count == 1)
        }
        let without = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: without) == 0 && !without.lines.contains { $0.contains("Windows") })
    }

    /// What is unlocked already is in an agent while the code is built. Where that code may be root, the run stops.
    @Test func inWSLAnUnlockThatIsThereAlreadyIsNotHidden() throws {
        let home = home
        func host(_ status: String, code: Int32 = 0, reach: Bool) -> FakeRunHost {
            let host = FakeRunHost(isWSL: true, answer: home.answer { $0.words.contains("status") ? (code, status) : nil })
            host.windowsInReach = WindowsReach(interop: reach)
            return host
        }
        for (status, what) in [(#"{"session":{"state":"none"},"store":{"state":"unlocked"}}"#, "the secret store is unlocked"),
                               (#"{"session":{"state":"kept"},"store":{"state":"locked"}}"#, "an Apple ID session is kept"),
                               (#"{"session":{"state":"kept"},"store":{"state":"unlocked"}}"#, "the secret store is unlocked and an Apple ID session is kept")] {
            for target in [[home.project], ["--config", home.overlay], [home.project, "--to", "finalize"]] {
                let alone = host(status, reach: false)
                #expect(try home.run(target, docker: false, host: alone) == 0)
                #expect(alone.lines.contains { $0.contains("note: \(what) already, and stays so while the project's code is built (`xless lock` ends it)") }, "\(alone.lines)")
                let reached = host(status, reach: true)
                do {
                    let code = try home.run(target, docker: false, host: reached)
                    Issue.record("it ran: \(code)")
                } catch let error as XlessError {
                    #expect(error.cause.contains(what) && error.fix.contains("xless lock"), "\(error)")
                }
                #expect(!reached.allSteps.contains { $0.words.contains("ship") })
            }
        }
        // what cannot be told is said to be possible
        for (status, code) in [("", 0), ("no JSON", 0), ("{}", 0), (#"{"session":{"state":"none"},"store":{"state":"locked"}}"#, 1)] as [(String, Int32)] {
            let unknown = host(status, code: code, reach: true)
            #expect(try home.run([home.project], docker: false, host: unknown) == 0)
            #expect(unknown.lines.contains { $0.contains("what is unlocked already stays so while the project's code is built (`xless lock` ends it)") })
        }
        // it is told of the session, whose agent is looked at too
        let session = host(#"{"session":{"state":"none"},"store":{"state":"unlocked"}}"#, reach: false)
        #expect(try home.run([home.project], docker: false, host: session, session: "/agent") == 0)
        #expect(session.allSteps.first { $0.words.contains("status") }?.environment["XLESS_SESSION"] == "/agent" && session.lines.contains { $0.contains("unlocked already") })
        #expect(!session.lines.contains { $0.contains("asked after that") })
    }

    /// Not after the whole build.
    @Test func inWSLARunThatMayNotAskIsRefusedBeforeTheBuild() throws {
        let home = home
        func host(_ store: String) -> FakeRunHost { FakeRunHost(isWSL: true, answer: home.answer { $0.words.contains("status") ? (0, #"{"session":{"state":"none"},"store":{"state":"\#(store)"}}"#) : nil }) }
        for store in ["locked", "unavailable"] {
            for target in [[home.project], ["--config", home.overlay]] {
                let refused = host(store)
                do {
                    let code = try home.run(target, docker: false, host: refused, environment: ["XLESS_NO_INPUT": "1"])
                    Issue.record("it ran: \(code)")
                } catch let error as XlessError {
                    #expect(error.exitCode == 23 && error.fix.contains("--to finalize") && error.fix.contains("xless unlock") && error.fix.contains("--from sign"), "\(error)")
                }
                #expect(!refused.allSteps.contains { $0.words.contains("ship") || $0.words.contains("next-build") })
            }
            #expect(try home.run([home.project, "--to", "finalize"], docker: false, host: host(store), environment: ["XLESS_NO_INPUT": "1"]) == 0)
            #expect(try home.run([home.project], docker: false, host: host(store), environment: ["XLESS_NO_INPUT": "0"]) == 0)
            // nothing of the store's is needed
            #expect(try home.run([home.project], docker: false, host: host(store), environment: try home.files().merging(["XLESS_NO_INPUT": "1"]) { $1 }) == 0)
        }
        // an overlay's build number is asked before the build: that step answers for itself
        let number = host("locked")
        #expect(try home.run(["--config", home.overlay, "--to", "finalize"], docker: false, host: number, environment: ["XLESS_NO_INPUT": "1"]) == 0)
        #expect(number.allSteps.contains { $0.words.contains("next-build") && $0.environment["XLESS_NO_INPUT"] == "1" })
        for store in ["unlocked", "helper"] { #expect(try home.run([home.project], docker: false, host: host(store), environment: ["XLESS_NO_INPUT": "1"]) == 0) }
    }

    /// In WSL every step that runs code of the project, or reads what is in it, is confined: what is not is an xless of its own or docker.
    @Test func inWSLWhatRunsTheProjectIsConfined() throws {
        try home.write("ov/rn.yml", "type: react-native\nsource: ../src\nteamID: ABCDE12345\n")
        var confined: [String] = []
        for target in [[home.project], [home.project, "--to", "finalize"], [home.project, "--to", "package"], ["--config", home.overlay], ["--config", home.overlay, "--to", "finalize"],
                       ["--config", home.overlay, "--platform", "macos"], ["--config", "\(home.root)/ov/rn.yml"], ["--config", "\(home.root)/ov/rn.yml", "--destination", "simulator"]] {
            for docker in [false, true] {
                let host = FakeRunHost(programs: ["docker", "xless", "git"], isWSL: true, answer: home.answer())
                _ = try home.run(target, docker: docker, host: host, session: docker ? "/agent" : nil)
                for step in host.allSteps {
                    let builds = step.words.contains("ship") && !step.line.contains("--from sign") && step.words[0] == "xless"
                    #expect(step.confined == (builds || !["xless", "docker"].contains(step.words[0])), "\(step.line)")
                    if step.confined { confined.append(step.words[0]) }
                }
            }
        }
        #expect(Set(confined) == ["xless", "git"])
    }

    @Test func inWSLARunThatBuildsNothingIsAsElsewhere() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run([home.project, "--from", "sign"], docker: false, host: host) == 127) // the fake session does not start
        #expect(host.became?.prefix(2) == ["xless", "session"])
        let inside = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run([home.project, "--from", "sign"], docker: false, host: inside, unlocked: true) == 0)
        #expect(inside.allSteps.last?.words == ["xless", "ship", "--platform", "ios", "--from", "sign"])
        // no Xcode is looked for
        let notes = Notes()
        _ = try home.run([home.project, "--to", "finalize"], docker: false, host: FakeRunHost(isWSL: true, answer: home.answer()), prepareMac: { _, _, _ in notes.add("asked") })
        #expect(notes.lines.isEmpty)
        // in containers nothing is different
        for wsl in [true, false] {
            let container = FakeRunHost(isWSL: wsl, answer: home.answer())
            #expect(try home.run([home.project], docker: true, host: container, session: "/agent") == 0)
            #expect(container.allSteps.filter { $0.isContainer }.count == 1 && container.allSteps.allSatisfy { !$0.confined } && !container.lines.contains { $0.contains("in WSL") })
        }
    }

    /// An overlay's next-build step asks too, when it needs the key: for itself, and keeps nothing.
    @Test func inWSLAnOverlayThatBuildsNativelyUnlocksNothing() throws {
        let host = FakeRunHost(isWSL: true, answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: false, host: host) == 0)
        #expect(host.became == nil)
        let build = try #require(host.allSteps.first { $0.line.contains("--to finalize") })
        #expect(build.confined && build.environment["XLESS_NO_SECRET_STORE"] == "1")
        #expect(host.allSteps.filter(\.confined).count == 1)
        #expect(host.allSteps.filter { $0.environment["XLESS_RUN_KEEPS_NOTHING"] == "1" }.map { $0.words.contains("next-build") } == [true])
        let elsewhere = FakeRunHost(answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: false, host: elsewhere) == 127 && elsewhere.became != nil)
        for (wsl, docker) in [(false, false), (false, true), (true, true)] {
            let other = FakeRunHost(isWSL: wsl, answer: home.answer())
            #expect(try home.run(["--config", home.overlay], docker: docker, host: other, unlocked: true) == 0)
            #expect(other.allSteps.contains { $0.words.contains("next-build") } && other.allSteps.allSatisfy { $0.environment["XLESS_RUN_KEEPS_NOTHING"] == nil })
        }
    }

    /// Any other Linux: one xless ship, in the project, inside the session that was unlocked up front.
    @Test func nativelyOnLinuxItIsOne() throws {
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: host, unlocked: true) == 0)
        #expect(host.allSteps.filter { $0.words.contains("ship") }.map(\.words) == [["xless", "ship", "--platform", "ios"]])
        #expect(!host.splitsNative && FakeRunHost(isMac: true).splitsNative && FakeRunHost(isWSL: true).splitsNative)
        // --from is ship's to read
        let odd = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project, "--to", "finalize", "--from", "nothing"], docker: false, host: odd) == 0)
    }

    @Test func inWSLAConfigurationThatTheBuildChangedIsNotSigned() throws {
        let home = try RunHome(), file = "\(home.project)/xless.yml"
        let host = FakeRunHost(isWSL: true, answer: home.answer { step in
            if step.words.contains("finalize") { try? "bundleID: app.other\n".write(toFile: file, atomically: true, encoding: .utf8) }
            return nil
        })
        #expect(try home.run([home.project], docker: false, host: host) == 2)
        #expect(host.allSteps.filter { $0.words.contains("ship") }.count == 1)
        #expect(host.lines.contains { $0.contains("so nothing is signed") })
    }

    /// What it says is what counts: the build and the signature are told to take this and nothing else.
    @Test func onAMacAnXlessYmlThatIsALinkIsFollowed() throws {
        let home = try RunHome(), file = "\(home.project)/xless.yml"
        try FileManager.default.moveItem(atPath: file, toPath: "\(home.root)/shared.yml")
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: "\(home.root)/shared.yml")
        let host = FakeRunHost(isMac: true, answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: host, environment: home.files(), session: "/agent") == 0)
        #expect(host.allSteps.filter { $0.words.contains("ship") }.count == 2)
    }

    @Test func onAMacWhatANativeRunNeedsIsThereBeforeAnythingIsAsked() throws {
        struct Asked: Error {}
        for (mac, docker, arguments, expected) in [(true, false, ["--to", "finalize"], ["- builds"]), (true, false, [], ["- builds signs"]), (true, true, ["--to", "finalize"], []),
                                                   (true, false, ["--from", "finalize"], ["- builds signs"]), (true, false, ["--from", "sign"], ["- signs"]),
                                                   (true, false, ["--from=package"], ["-"]), (true, false, ["--from", "upload"], ["-"]),
                                                   (true, false, ["--destination", "simulator"], ["- builds"]), (false, false, ["--to", "finalize"], []), (true, false, ["--dry-run"], [])] as [(Bool, Bool, [String], [String])] {
            let notes = Notes()
            _ = try home.run([home.project] + arguments, docker: docker, host: FakeRunHost(isMac: mac, answer: home.answer()), environment: home.files(), session: "/agent",
                             prepareMac: { pin, builds, signs in notes.add((pin ?? "-") + (builds ? " builds" : "") + (signs ? " signs" : "")) })
            #expect(notes.lines == expected)
        }
        let host = FakeRunHost(isMac: true, answer: home.answer())
        #expect(throws: Asked.self) { try home.run([home.project], docker: false, host: host, prepareMac: { _, _, _ in throw Asked() }) }
        #expect(host.allSteps.isEmpty && host.became == nil)
    }

    @Test func aProjectIsBuiltForTheSimulatorOnAMacNatively() throws {
        let host = FakeRunHost(isMac: true, answer: home.answer())
        #expect(try home.run([home.project, "--destination", "simulator"], docker: false, host: host, environment: home.files()) == 0)
        let ship = try #require(host.allSteps.last)
        #expect(ship.words == ["xless", "ship", "--platform", "ios", "--destination", "simulator"])
        #expect(ship.environment["XLESS_NO_SECRET_STORE"] == "1" && ship.environment["XLESS_DIST_KEY"] == nil)
        for (mac, docker) in [(true, true), (false, false), (false, true)] {
            let other = FakeRunHost(isMac: mac, answer: home.answer())
            #expect(try home.run([home.project, "--destination", "simulator"], docker: docker, host: other, environment: home.files()) == 2)
            #expect(other.lines.contains { $0.contains("--destination simulator needs --config") })
        }
    }

    /// What its sandbox opens holds no secret, as what a container mounts.
    @Test func onAMacAnOverlayIsBuiltNativelyInThreeSteps() throws {
        var secrets = try home.files()
        let notes = Notes(), host = FakeRunHost(isMac: true, answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: false, host: host, environment: secrets, session: "/agent",
                             prepareMac: { pin, builds, signs in notes.add("\(pin ?? "-") \(builds) \(signs)") }) == 0)
        #expect(notes.lines == ["- true true"])
        let ships = host.allSteps.filter { $0.words.contains("ship") }
        #expect(ships.count == 2 && ships[0].line.contains("--from build --to finalize") && ships[1].line.contains("--from sign --to upload"))
        #expect(secretsIn(ships[0], secrets).isEmpty && ships[0].environment["XLESS_NO_SECRET_STORE"] == "1" && ships[1].environment["XLESS_DIST_KEY"] == "DIST-VALUE")
        func refused(_ environment: [String: String], _ why: String) throws {
            for (mac, code) in [(true, Int32(2)), (false, 0)] { // (elsewhere nothing is opened)
                let host = FakeRunHost(isMac: mac, answer: home.answer())
                #expect(try home.run(["--config", home.overlay], docker: false, host: host, environment: environment) == code)
                #expect(host.lines.contains { $0.contains(why) && $0.contains("readable to the app's build code") } == mac, "\(host.lines)")
                #expect(mac == !host.allSteps.contains { $0.words.contains("ship") })
            }
        }
        for (place, what) in [("src", "is inside the app source"), ("ov", "is inside the overlay's directory")] {
            secrets["XLESS_DIST_KEY_FILE"] = try home.write("\(place)/dist.pem", "dist")
            try refused(secrets, what)
        }
        secrets["XLESS_DIST_KEY_FILE"] = nil
        secrets["XLESS_SOURCE"] = home.home
        try refused(secrets, "holds your home directory")
    }

    @Test func theStoresSecretsGoContainerByContainer() throws {
        let home = home
        let left = Notes()
        let host = FakeRunHost(answer: home.answer { step in
            guard step.isContainer else { return nil }
            left.add(((try? FileManager.default.contentsOfDirectory(atPath: home.secrets)) ?? []).sorted().joined(separator: " "))
            return nil
        })
        #expect(try home.run(["--config", home.overlay], docker: true, host: host, session: "/agent") == 0)
        #expect(left.lines == ["next sign", "sign", "sign"])
        let steps = containers(host)
        #expect(steps.map { $0.words.filter { $0.contains("dst=/secrets/store") } } == [["type=bind,src=\(home.secrets)/next,dst=/secrets/store,readonly"], [],
                                                                                        ["type=bind,src=\(home.secrets)/sign,dst=/secrets/store,readonly"]])
        let written = try #require(host.allSteps.first { $0.words.contains("materialize") && !$0.words.contains("--check") })
        #expect(written.environment["XLESS_SESSION"] == "/agent")
        #expect(!home.exists(home.secrets), "removed when the run ended")
        // each file, for a fault of the run's own that leaves no time for that
        let files = ["next", "sign"].flatMap { set in ["ASC_KEY_P8", "ASC_KEY_ID", "ASC_ISSUER_ID"].map { "\(home.secrets)/\(set)/\($0)" } } + ["\(home.secrets)/sign/XLESS_DIST_KEY"]
        #expect(Set(host.removedOnFault) == Set(files + ["", "/next", "/sign"].map { home.secrets + $0 }))
        if case .file(let path) = written.output { #expect(!home.exists(path)) } else { Issue.record("not to a file") }
    }

    @Test func whatFailsEndsTheRunWithItsExitCodeAndNothingLeft() throws {
        let home = home
        let host = FakeRunHost(answer: home.answer { $0.line.contains("--to finalize") ? (17, "") : nil })
        #expect(try home.run(["--config", home.overlay], docker: true, host: host) == 17)
        #expect(containers(host).count == 2 && host.lines.last == "==> xless exited with code 17")
        #expect(!home.exists(home.secrets))
        #expect(try FileManager.default.contentsOfDirectory(atPath: "\(home.home)/.cache/xless/locks").isEmpty)
        let store = FakeRunHost(answer: home.answer { $0.words.contains("materialize") ? (12, "") : nil })
        #expect(try home.run(["--config", home.overlay], docker: true, host: store) == 12)
        #expect(containers(store).isEmpty && store.lines.last == "==> xless exited with code 12 (the secret store)")
    }

    /// A run that is stopped in its build, with this docker.
    private func stopped(_ docker: @escaping @Sendable (FakeRunHost, RunStep) -> FakeRunHost.Answer?) async -> (FakeRunHost, Int32?) {
        let home = home
        let inBuild = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        let well = home.answer()
        let host = FakeRunHost { host, step in
            if let answer = docker(host, step) { return answer }
            guard step.line.contains("--to finalize") else { return well(host, step) }
            inBuild.signal()
            go.wait()
            return (143, "")
        }
        let thread = Thread { _ = try? home.run(["--config", home.overlay], docker: true, host: host) }
        thread.start()
        let code = await withCheckedContinuation { done in
            DispatchQueue.global().async {
                inBuild.wait()
                done.resume(returning: host.askToStop(143))
                go.signal()
            }
        }
        return (host, code)
    }

    @Test func aStopRemovesWhatTheRunHas() async throws {
        let home = home, left = Notes()
        let (host, code) = await stopped { _, step in
            guard step.isCleanUp("ps") else { return nil }
            if home.exists(home.secrets) { left.add("the secrets") }
            return (0, "c0ffee\n")
        }
        #expect(code == 143)
        #expect(left.lines.isEmpty, "they go before anything that may hang")
        #expect(!home.exists(home.secrets))
        #expect(try FileManager.default.contentsOfDirectory(atPath: "\(home.home)/.cache/xless/locks").isEmpty)
        #expect(host.killed.count == 1, "the step")
        let last = host.allSteps.suffix(2)
        #expect(last.first?.line.hasPrefix("docker ps -aq --filter label=xless.run=4242.") == true && last.last?.line == "docker rm -f c0ffee")
        #expect(!host.allSteps.contains { $0.line.contains("--from sign") }, "and no step after it")
    }

    @Test func aDockerThatHangsHoldsUpNoStop() async throws {
        let (silent, code) = await stopped { _, step in step.isCleanUp("ps") ? (FakeRunHost.hangs, "") : nil }
        #expect(code == 143 && silent.limits == [15] && silent.killed.count == 2, "the step, and that docker")
        #expect(silent.lines.last?.contains("docker does not answer; remove what may be left of this run's containers with: docker rm -f $(docker ps -aq --filter label=xless.run=4242.") == true)
        #expect(!home.exists(home.secrets))
        #expect(try FileManager.default.contentsOfDirectory(atPath: "\(home.home)/.cache/xless/locks").isEmpty)
        let (slow, _) = await stopped { _, step in step.isCleanUp("ps") ? (0, "c0ffee\n") : step.words.contains("c0ffee") ? (FakeRunHost.hangs, "") : nil }
        #expect(slow.limits == [15, 15] && slow.lines.last == "testflight: could not remove this run's containers; remove them with: docker rm -f c0ffee")
        // asked once more: it ends at once
        let (asked, again) = await stopped { host, step in
            guard step.isCleanUp("ps") else { return nil }
            host.more = 1
            return (0, "c0ffee\n")
        }
        #expect(again == 143 && asked.lines.last?.contains("docker does not answer") == true)
    }

    @Test func noSecretMayBeInWhatTheBuildContainerMounts() throws {
        func refused(_ environment: [String: String], _ what: String, unseen: Swift.Set<String> = []) throws {
            let host = FakeRunHost(answer: home.answer())
            host.unseen = unseen
            #expect(try home.run(["--config", home.overlay], docker: true, host: host, environment: environment) == 2)
            #expect(host.lines.last?.contains(what) == true, "\(host.lines)")
            #expect(containers(host).isEmpty && !home.exists(home.secrets))
        }
        var secrets = try home.files()
        secrets["XLESS_DIST_KEY_FILE"] = try home.write("src/key.pem", "k")
        try refused(secrets, "is inside the app source")
        secrets["XLESS_DIST_KEY_FILE"] = try home.write("ov/key.pem", "k")
        try refused(secrets, "is inside the overlay's directory")
        // nor does a name that starts with a mark that combines with the "/" before it
        for mark in ["\u{301}", "\u{200D}", "\u{FE0F}"] {
            for (place, what) in [("src", "is inside the app source"), ("ov", "is inside the overlay's directory")] {
                try FileManager.default.createDirectory(atPath: "\(home.root)/\(place)/\(mark)keys", withIntermediateDirectories: true)
                secrets["XLESS_DIST_KEY_FILE"] = try home.write("\(place)/\(mark)keys/key.pem", "k")
                try refused(secrets, what)
            }
            try FileManager.default.createDirectory(atPath: "\(home.root)/src/\(mark)run", withIntermediateDirectories: true)
            try refused(["XDG_RUNTIME_DIR": "\(home.root)/src/\(mark)run"], "which is mounted into the build container; point XDG_RUNTIME_DIR elsewhere")
        }
        // a link to it does not hide it
        try FileManager.default.createSymbolicLink(atPath: "\(home.root)/link.pem", withDestinationPath: "\(home.root)/ov/key.pem")
        secrets["XLESS_DIST_KEY_FILE"] = "\(home.root)/link.pem"
        try refused(secrets, "is inside the overlay's directory")
        try refused(["XDG_RUNTIME_DIR": "\(home.root)/src"], "which is mounted into the build container; point XDG_RUNTIME_DIR elsewhere")
        try refused(["XLESS_TESTFLIGHT_ENV": home.write("src/x.env", "A=1\n")], "ENV_FILE")
        // what cannot be told is refused: a home that is not there
        try refused(["HOME": "\(home.root)/none"], "cannot tell where your home directory is (HOME: \(home.root)/none, which is not there, or not to be seen)")
        try refused(["HOME": ""], "cannot tell where your home directory is (HOME is empty)")
        // a mount, or a place for the secrets, that cannot be seen: it is not taken for one that is not there
        let cache = "\(home.home)/.cache/xless"
        for unseen in ["\(cache)/work", "\(cache)/downloads", "\(cache)/inputs", "\(home.root)/run/xless"] {
            try refused([:], "cannot tell where \(unseen) is", unseen: [unseen])
        }
        try refused(["XDG_RUNTIME_DIR": "\(home.root)/none"], "cannot tell where \(cache)/secrets is", unseen: ["\(cache)/secrets"])
        // nor is a secret's file, also one that this run does not need
        let closed = "\(home.root)/src/closed"
        try FileManager.default.createDirectory(atPath: closed, withIntermediateDirectories: true)
        secrets["XLESS_DIST_KEY_FILE"] = try home.write("dist.pem", "dist")
        secrets["XLESS_DEVID_KEY_FILE"] = try home.write("src/closed/key.pem", "k")
        try refused(secrets, "is inside the app source")
        defer { chmod(closed, 0o700) }
        chmod(closed, 0)
        if geteuid() != 0 { try refused(secrets, "cannot tell where \(closed)/key.pem is") }
        try refused(["XLESS_SOURCE": home.home], "holds your home directory")
        try refused(["XLESS_SOURCE": home.root], "holds your home directory")
        try refused(["XLESS_SOURCE": "/"], "holds your home directory")
        #if os(macOS)
        // the data volume, which holds /Users and all the user's: macOS shows its folders in / too
        for volume in ["/System/Volumes/Data", "/System/Volumes", "/System"] { try refused(["XLESS_SOURCE": volume], "holds your home directory") }
        #endif
    }

    @Test func theEnvFileIsDataAndWinsOverTheEnvironment() throws {
        let marker = "\(home.root)/ran"
        let file = try home.write("testflight.env", "ASC_KEY_ID=FILEID\nXLESS_IMAGE='img:1'\n")
        home.images.add(xcode: "26.6", build: "17F113", name: "img:1", layers: ["mine"], id: "sha256:mine")
        let host = FakeRunHost(answer: home.answer())
        var environment = try home.files()
        environment["XLESS_TESTFLIGHT_ENV"] = file
        environment["XLESS_IMAGE"] = "img:0"
        #expect(try home.run(["--config", home.overlay], docker: true, host: host, environment: environment) == 0)
        #expect(containers(host)[1].image == "sha256:mine" && containers(host)[0].environment["ASC_KEY_ID"] == "FILEID")
        try home.write("testflight.env", "A=1\nB=$(touch \(marker))\n")
        let refused = FakeRunHost(answer: home.answer())
        #expect(try home.run(["--config", home.overlay], docker: true, host: refused, environment: environment) == 2)
        #expect(refused.lines.last?.contains("testflight.env, line 2 ") == true && !home.exists(marker) && refused.allSteps.isEmpty)
    }

    @Test func aProblemOfTheEnvFileSaysNothingOfAValue() throws {
        let file = try home.write("testflight.env", "A=1\nXLESS_DEMO_PASSWORD=\"hunter$SecretTail9\"\n")
        let host = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project], docker: false, host: host, environment: ["XLESS_TESTFLIGHT_ENV": file]) == 2)
        #expect(host.lines.last?.contains("testflight.env, line 2 ") == true && host.lines.last?.contains("XLESS_DEMO_PASSWORD") == true)
        #expect(!host.lines.joined().contains("Secret") && !host.lines.joined().contains("hunter"))
    }

    /// What is not a file (/dev/null, a pipe) is not read, as if it were not there.
    @Test func anEnvFileIsARegularFile() throws {
        let pipe = "\(home.root)/pipe"
        #expect(mkfifo(pipe, 0o600) == 0)
        for file in ["/dev/null", pipe, home.home] {
            let host = FakeRunHost(answer: home.answer())
            #expect(try home.run([home.project, "--to", "finalize"], docker: false, host: host, environment: ["XLESS_TESTFLIGHT_ENV": file]) == 0)
            #expect(!host.lines.contains { $0.contains("testflight.env") || $0.hasPrefix("note: ") })
        }
        for arguments in [["--config", "/dev/null"], ["--config", pipe]] {
            let host = FakeRunHost(answer: home.answer())
            #expect(try home.run(arguments, docker: false, host: host) == 2)
            #expect(host.lines.last?.hasSuffix("not found") == true)
        }
    }

    /// Once per run: not again when it starts anew inside a session.
    @Test func theEnvFileIsNamedAsTheOldWay() throws {
        let file = try home.write("testflight.env", "XLESS_IMAGE=x\n")
        for (unlocked, count) in [(false, 1), (true, 0)] {
            let host = FakeRunHost(answer: home.answer())
            #expect(try home.run([home.project, "--to", "finalize"], docker: false, host: host, environment: ["XLESS_TESTFLIGHT_ENV": file], unlocked: unlocked) == 0)
            #expect(host.lines.filter { $0.hasPrefix("note: ") && $0.contains(file) && $0.contains("xless secrets import-env") }.count == count)
            #expect(host.output.isEmpty)
        }
        let none = FakeRunHost(answer: home.answer())
        #expect(try home.run([home.project, "--to", "finalize"], docker: false, host: none) == 0)
        #expect(!none.lines.contains { $0.hasPrefix("note: ") })
    }

    @Test func aRunThatStopsBeforeSigningNeedsNoSecret() throws {
        for (arguments, docker) in [(["--config", home.overlay, "--build-number", "3", "--to", "finalize"], true), ([home.project, "--to", "finalize"], false)] {
            let host = FakeRunHost(answer: home.answer())
            #expect(try home.run(arguments, docker: docker, host: host) == 0)
            #expect(host.lines.last == "==> TestFlight: stopped after finalize (--to), nothing delivered")
            #expect(!host.allSteps.contains { $0.words.contains("materialize") })
        }
    }

    @Test func aMacRunShipsItsTwoChannels() throws {
        let host = FakeRunHost(answer: home.answer { step in
            step.line.contains("app-store") ? (0, "x\n/cache/work/a/A.pkg\n") : step.line.contains("--to package") ? (0, "/cache/work/a/A.dmg\n") : nil
        })
        #expect(try home.run(["--config", home.overlay, "--platform", "macos", "--to", "upload"], docker: true, host: host) == 0)
        #expect(host.lines.suffix(3) == ["==> DMG: \(home.home)/.cache/xless/work/a/A.dmg", "==> PKG: \(home.home)/.cache/xless/work/a/A.pkg", "==> DMG build finished"])
        let steps = containers(host)
        #expect(steps.count == 3 && steps[1].line.contains("/sign,dst=/secrets/store") && !steps[1].line.contains("INSTALLER") && steps[2].line.contains("/appstore,dst=/secrets/store"))
    }

    @Test func aFileThatIsNotYAMLIsAConfigurationError() throws {
        try home.write("ov/app.yml", "type: [")
        do {
            _ = try home.run(["--config", home.overlay], docker: true, host: FakeRunHost())
            Issue.record("no error")
        } catch { #expect((error as? XlessError)?.exitCode == 10) }
    }
}
