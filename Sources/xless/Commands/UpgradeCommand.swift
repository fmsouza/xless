import ArgumentParser
import Foundation
import XlessCore
#if os(Windows)
import CXlessWindows
#endif

struct UpgradeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upgrade",
        abstract: "Replace this xless with the latest release (or another one), where it is installed.",
        discussion: """
        Installs the release as the install line does, into the install this xless runs from: on Linux and macOS the release's \
        own install.sh (checked against the release's SHA256SUMS first, as the package is), on Windows the same steps in \
        %LOCALAPPDATA%\\Programs\\xless. Nothing is replaced before the download is checked: the checksums always, the \
        provenance attestations with gh where it is installed and signed in (it says when they were not checked). A failure \
        or Ctrl-C puts the previous xless back. Your secret store, config.yml and the native install are left as they are. \
        It asks first (--yes answers), and goes to an older release only when --version names it.

          xless upgrade --check            # a newer release? exit code 1: yes, 0: no
          xless upgrade                    # to the latest
          xless upgrade --version 1.4.0    # to that one

        XLESS_RELEASE_BASE says where the releases are, as for the install line. docs/install.md#upgrade.
        """)

    @Option(name: .customLong("version"), help: ArgumentHelp("The release to install (default: the latest). An older one only when named here.", valueName: "x.y.z"))
    var version: String?
    @Flag(help: "Only say what is installed and what the latest release is, and change nothing. Exit code 0: this is the latest; 1: a newer one is out.")
    var check = false
    @Flag(help: "With --check: print JSON ({installed, latest, newer, notes}).")
    var json = false
    @OptionGroup var confirmation: YesOption

    func validate() throws {
        if json && !check { throw ValidationError("--json goes with --check") }
        if check && version != nil { throw ValidationError("--check says what the latest release is: leave --version out") }
    }

    func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let download = ReleaseDownload(place: try ReleasePlace(env: env), target: .here)
        let runner = UpgradeRun.live(download: download, env: env, yes: confirmation.yes)
        if check {
            if try await runner.check(json: json) { throw ExitCode(1) }
        } else {
            try await runner.upgrade(requested: version)
        }
    }
}

/// `xless upgrade` with what it asks of the system handed in (tests give their own).
struct UpgradeRun {
    var current = XlessVersion.current
    var download: ReleaseDownload
    var facts: () -> SelfInstall.Facts
    var confirm: (String) throws -> Bool
    var install: (String, SelfInstall, (String) -> Void) async throws -> Void
    /// After the install: what is said of the agents that it ended (nil: none).
    var ended: () -> String? = { nil }
    var say: (String) -> Void = { print($0) }

    /// Prints what is installed and the latest; true when the latest is newer.
    func check(json: Bool) async throws -> Bool {
        let found = try await Upgrade(current: current, download: download).check()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            say(String(decoding: try encoder.encode(found), as: UTF8.self))
        } else {
            say("installed: xless \(found.installed)")
            say("latest:    xless \(found.latest)\(found.newer ? " (newer)" : "")")
            say("release notes: \(found.notes)")
            say(found.newer ? "upgrade with: xless upgrade"
                : ReleaseVersion.parse(current) == nil ? "this xless is a build from source, which xless upgrade does not replace" : "this xless is up to date")
        }
        return found.newer
    }

    func upgrade(requested: String?) async throws {
        let installed = try SelfInstall.locate(facts())
        let upgrade = Upgrade(current: current, download: download)
        switch try await upgrade.choose(requested: requested, latest: { try await download.latest() }) {
        case .nothing(let text):
            say(text)
        case .install(let version, let older):
            say("xless \(current) → \(version), in \(installed.prefix.path)")
            say("release notes: \(download.place.notes(version))")
            if older { say(Upgrade.olderWarning(version, current: current)) }
            guard try confirm(older ? "Install the older xless \(version)?" : "Upgrade to xless \(version)?") else {
                say("nothing was changed")
                return
            }
            try await install(version, installed, say)
            say("xless \(version) is installed (it was \(current)). What changed: \(download.place.notes(version))")
            if let ended = ended() { say(ended) }
            if !download.target.isWindows {
                say("The previous version's image and kits (with --docker) and an older native install stay on disk: `xless clean --old` lists and removes them.")
            }
        }
    }

    static func live(download: ReleaseDownload, env: [String: String], yes: Bool) -> UpgradeRun {
        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let confirm: (String) throws -> Bool = { question in
            try AccountConfirm.confirm(question, action: "upgrading xless", yes: yes, stage: .upgrade, terminal: {
                try? TerminalPrompter(stage: .upgrade, what: "a confirmation", need: "the confirmation is read from a terminal, and there is none", fix: "re-run with --yes")
            })
        }
        #if os(Windows)
        let facts = SelfInstall.Facts(executable: executable, version: XlessVersion.current, windows: true, programs: UserPaths.programs, user: nil,
                                      elevated: xless_is_elevated() != 0 && env.variable("XLESS_ALLOW_ELEVATED") != "1")
        #else
        let facts = SelfInstall.Facts(executable: executable, version: XlessVersion.current, windows: false, programs: nil, user: geteuid())
        #endif
        #if os(Windows) || XLESS_WINDOWS_TARGETS
        let windows = WindowsUpgrade(download: download)
        return UpgradeRun(download: download, facts: { facts }, confirm: confirm, install: { try await windows.install($0, into: $1, say: $2) })
        #else
        let agents = Agents()
        let posix = PosixUpgrade(download: download, env: env, beforeReplacing: { agents.end() })
        return UpgradeRun(download: download, facts: { facts }, confirm: confirm, install: { try await posix.install($0, into: $1, say: $2) },
                          ended: { agents.said })
        #endif
    }

    /// The agents of this xless, which the new one does not use: ended as `xless lock` ends them, right before the install.
    final class Agents: @unchecked Sendable {
        private(set) var said: String?
        func end() {
            do {
                let locked = try HeldSecrets.agents.lockAll()
                if locked.ended > 0 { said = "The xless agent that kept your unlock was ended: the next command asks for the passphrase again (`xless unlock` keeps it again)." }
            } catch {
                said = "The xless agent that may keep your unlock could not be ended (\(error)): `xless lock` ends it."
            }
        }
    }
}
