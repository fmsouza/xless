import ArgumentParser
import Foundation
import XlessASC
import XlessCore
import XlessReview
import XlessStore

struct ReleaseCheckCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Look for what App Review is likely to send back: in the built app, its appstore/ listing and (--online) App Store Connect.",
        discussion: """
        Offline by default, and the same on every system: reads the build (--build <.app or .ipa>, else the one the \
        project's last `xless run` signed or packaged) and the appstore/ directory. Each finding names its rule, the \
        guideline or upload error it comes from, the file, key or binary, and the fix: error (likely rejection), \
        warning (a risk) or note. What only a person can judge is listed as not checked, never as passing. \
        `release submit` runs the same check in its pre-flight (--no-check leaves it out).

        --online also asks App Store Connect about the build (uploaded, processed, export compliance) and opens the \
        listing's privacy policy and support URLs. --ignore <rule> (or app.yml's reviewCheck.ignore, with a reason) \
        lists a rule's findings as ignored. The rules: docs/release-check.md.

          xless release check
          xless release check --build .xless/build/ios/out/Hello.ipa --json
          xless release check --online

        Exit codes: 0 no error found, 21 an error (a likely rejection), 20 the check could not run.
        """)

    @Option(help: ArgumentHelp("The built app to check: an .app directory or an .ipa (default: .xless/build/<platform>/signed/*.app, else out/*.ipa).", valueName: "path"))
    var build: String?
    @Option(help: ArgumentHelp("ios, macos, tvos or visionos: which build to look for (default: app.yml's, else ios).", valueName: "platform"))
    var platform: String?
    @OptionGroup var directory: StoreDirOption
    @Option(help: ArgumentHelp("Report this rule's findings as ignored (repeatable); app.yml's reviewCheck.ignore keeps an exception with its reason.", valueName: "rule"))
    var ignore: [String] = []
    @Flag(help: "Also ask App Store Connect about the build, and open the listing's URLs.") var online = false
    @OptionGroup var team: TeamOption
    @OptionGroup var output: JSONOption
    @OptionGroup var trace: VerboseOption

    func validate() throws {
        if let platform, StorePlatform.parse(platform) == nil { throw ValidationError("--platform \(platform): use ios, macos, tvos or visionos") }
        for rule in ignore where ReviewRules.rule(rule) == nil {
            throw ValidationError("--ignore \(rule): not a rule; the rules are \(ReviewRules.all.map(\.id).joined(separator: ", "))")
        }
    }

    func run() async throws {
        var sources = ReleaseCheckCLI.sources(directory, platform: platform.flatMap(StorePlatform.parse))
        sources.build = build.map { URL(fileURLWithPath: $0).standardizedFileURL }
        for rule in ignore { sources.ignore[rule] = "--ignore on the command line" }
        var input = try sources.input()
        if online {
            var checked: [String] = []
            var found: [ReviewFinding] = []
            // App Store Connect first: what it needs (the store's passphrase) is asked before anything goes out.
            if let bundle = input.bundle {
                let (team, verbose) = (team.team, trace.verbose)
                let project = try directory.project()?.team
                found += try await AccountSession.run {
                    let session = try AccountSession.open(team: team, project: project, verbose: verbose)
                    return try await ReviewOnline.build(bundle, resources: session.resources)
                }
                checked.append("App Store Connect")
            }
            if let m = input.manifest {
                found += await ReviewOnline.urls(m, name: input.manifestName, transport: URLSessionTransport())
                checked.append("the listing's URLs")
            }
            input.online = found
            input.onlineChecked = checked
        }
        let report = ReviewCheck.run(input)
        if output.json { FileHandle.standardOutput.write(try report.json()) } else { print(report.text, terminator: "") }
        if report.errors > 0 { throw ExitCode(ReleaseExit.preflightFailed) }
    }
}

enum ReleaseCheckCLI {
    /// Where the check looks: the manifest directory and the project's builds (in the overlay's work copy with --config).
    /// - Parameter platform: App Store Connect's; nil: app.yml's, else IOS.
    static func sources(_ directory: StoreDirOption, platform: String?, env: [String: String] = ProcessInfo.processInfo.environment) -> ReviewSources {
        let dir = directory.url
        let manifestPlatform = FileManager.default.fileExists(atPath: dir.appendingPathComponent("app.yml").path) ? ManifestReader.read(dir).manifest.app.platform : nil
        let project = directory.configURL.map { StoreDirOption.workRoot($0, env: env) } ?? dir.deletingLastPathComponent()
        return ReviewSources(project: project, platform: platform ?? manifestPlatform ?? "IOS", manifestDir: dir)
    }
}
