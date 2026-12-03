import Foundation
import XlessCore

/// Linux and macOS: the release's own scripts/install.sh does the install, so that there is one way to install xless and
/// nothing to drift. xless downloads the package and that install.sh, checks both against the release's SHA256SUMS (and their
/// provenance attestations, with gh), lays them out as a release (`<dir>/download/v<version>/`) and runs that install.sh pinned
/// to the version, for this install's prefix, from there (XLESS_RELEASE_BASE=file://<dir>): what was checked is what is
/// installed. install.sh copies the new program beside the old one, swaps share/xless (keeping share/xless/vault, the secret
/// store with the default prefix) and renames the program into place, and puts the previous share/xless back on a failure or a
/// signal (which xless passes on to it).
struct PosixUpgrade {
    var download: ReleaseDownload
    var env: [String: String]
    /// The provenance of the files, before anything is replaced: throws when it does not check out.
    var provenance: ([URL]) throws -> Provenance.Outcome
    /// Right before install.sh runs (the agents of the old xless are ended: the new one does not use them).
    var beforeReplacing: () -> Void = {}
    /// Runs install.sh with these variables added to the environment.
    var run: (URL, [String: String]) throws -> Void

    init(download: ReleaseDownload, env: [String: String], provenance: (([URL]) throws -> Provenance.Outcome)? = nil, beforeReplacing: @escaping () -> Void = {},
         run: ((URL, [String: String]) throws -> Void)? = nil) {
        self.download = download
        self.env = env
        self.provenance = provenance ?? { try Provenance.check($0, env: env) }
        self.beforeReplacing = beforeReplacing
        self.run = run ?? { script, extra in
            do {
                try Shell.run("sh", [script.path], env: extra.mapValues { $0 }, baseEnvironment: env, stage: .upgrade)
            } catch let error as XlessError {
                throw XlessError(.upgrade, "install.sh did not install it: \(error.cause)",
                                 fix: "the previous xless is still installed (install.sh puts it back on a failure); see what it said, and run xless upgrade again")
            }
        }
    }

    func install(_ version: String, into install: SelfInstall, say: (String) -> Void) async throws {
        let fm = FileManager.default
        let target = download.target
        let work = Files.temporary.appendingPathComponent("xless-upgrade-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let release = work.appendingPathComponent("download/v\(version)")
        try fm.createDirectory(at: release, withIntermediateDirectories: true)

        let (text, sums) = try await download.sums(of: version)
        guard sums[target.installer] != nil else {
            throw XlessError(.upgrade, "the SHA256SUMS of xless \(version) does not list install.sh: a release from before `xless upgrade`",
                             fix: "install that release with the install line: \(InstallLine.posix(version: version, prefix: install.prefix.path))")
        }
        try Data(text.utf8).write(to: release.appendingPathComponent("SHA256SUMS"))
        say("downloading \(target.package(version))")
        let package = try await download.fetch(target.package(version), of: version, sums: sums, into: release)
        let script = try await download.fetch(target.installer, of: version, sums: sums, into: release)
        switch try provenance([package, script]) {
        case .verified: say("checked: the checksums, and the provenance attestations (built by fmsouza/xless's release workflow)")
        case .unchecked(let why): say("checked: the checksums; the provenance attestations were not (\(why))")
        }
        beforeReplacing()
        let uname = target.uname
        try run(script, ["XLESS_RELEASE_BASE": "file://\(work.path)", "XLESS_VERSION": version, "XLESS_PREFIX": install.prefix.path,
                         "XLESS_UNAME_S": uname.system, "XLESS_UNAME_M": uname.machine])
    }
}

/// A release file's build provenance attestation (Sigstore, made by the release workflow: docs/maintainers.md#releases),
/// checked with the GitHub CLI where it is installed and signed in. Without it the attestations are not checked, and the
/// upgrade says so; one that is checked and does not hold stops the upgrade before anything is replaced.
enum Provenance {
    enum Outcome: Equatable {
        case verified
        case unchecked(String)
    }

    static let repository = "fmsouza/xless"
    static let workflow = "fmsouza/xless/.github/workflows/release.yml"

    static func check(_ files: [URL], env: [String: String],
                      run: ((String, [String]) throws -> Void)? = nil) throws -> Outcome {
        let run = run ?? { try Shell.run($0, $1, baseEnvironment: env, stage: .upgrade) }
        guard isOnPath("gh", env: env) else { return .unchecked("needs gh, the GitHub CLI, which is not installed") }
        do { try run("gh", ["auth", "status", "--hostname", "github.com"]) } catch {
            return .unchecked("gh is not signed in: gh auth login")
        }
        for file in files {
            do {
                try run("gh", ["attestation", "verify", file.path, "--repo", repository, "--signer-workflow", workflow])
            } catch {
                let why = (error as? XlessError)?.cause ?? "\(error)"
                throw XlessError(.upgrade, "the provenance attestation of \(file.lastPathComponent) does not check out: \(why)",
                                 fix: "nothing was changed. Try again; if it stays, report it (https://github.com/fmsouza/xless/issues)")
            }
        }
        return .verified
    }

    static func isOnPath(_ name: String, env: [String: String]) -> Bool {
        (env["PATH"] ?? "").split(separator: ":").contains { dir in
            FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: String(dir)).appendingPathComponent(name).path)
        }
    }
}
