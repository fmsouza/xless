import Foundation
import Testing
import XlessCore
@testable import xless

// `xless upgrade` on Linux and macOS: the release's own scripts/install.sh (this checkout's), run by xless against a release
// laid out on disk (XLESS_RELEASE_BASE=file://…), from release 1.0.0 to 1.1.0 of a stub program. Nothing reaches GitHub.

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct Fixture {
    let dir: URL
    let prefix: URL
    let releases: TestReleases
    let target = ReleaseTarget.here
    /// PATH without gh (the tests that want one put a fake one first).
    let env: [String: String]

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-posix-upgrade-\(UUID().uuidString)")
        prefix = dir.appendingPathComponent("prefix")
        releases = TestReleases(root: dir.appendingPathComponent("rel"))
        let path = "/usr/bin:/bin:/usr/sbin:/sbin"
        env = ["PATH": path, "HOME": dir.appendingPathComponent("home").path, "TMPDIR": dir.path, "LC_ALL": "C"]
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("home"), withIntermediateDirectories: true)
        // 1.0.0, installed, with a secret store in share/xless/vault (where it is with the default prefix).
        try Self.write("#!/bin/sh\necho 1.0.0\n", prefix.appendingPathComponent("bin/xless"), executable: true)
        try Self.write("1.0.0\n", prefix.appendingPathComponent("share/xless/VERSION"))
        try Self.write("sealed", prefix.appendingPathComponent("share/xless/vault/secrets.vault"))
    }

    static func write(_ text: String, _ url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A script that a test runs is written so that no other thread's fork holds it open (CONTRIBUTING.md).
        if executable { try ExecutableFile.write(text, to: url, stage: .upgrade) } else { try Data(text.utf8).write(to: url) }
    }

    /// A release of `version`: its tarball (built with tar, as scripts/package-release.sh lays it out), install.sh, SHA256SUMS.
    func release(_ version: String, installSh: Bool = true, sums: [String: String] = [:], ownVault: Bool = false) throws {
        let top = target.top(version)
        let staging = dir.appendingPathComponent("staging-\(version)-\(UUID().uuidString)")
        try Self.write("#!/bin/sh\necho \(version)\n", staging.appendingPathComponent("\(top)/bin/xless"), executable: true)
        try Self.write("\(version)\n", staging.appendingPathComponent("\(top)/share/xless/VERSION"))
        if ownVault { try Self.write("the release's", staging.appendingPathComponent("\(top)/share/xless/vault/x")) }
        let tarball = dir.appendingPathComponent(target.package(version))
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        tar.arguments = ["tar", "-czf", tarball.path, "-C", staging.path, top]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)
        var files = [target.package(version): try Data(contentsOf: tarball)]
        if installSh { files["install.sh"] = try Data(contentsOf: repo.appendingPathComponent("scripts/install.sh")) }
        try releases.add(version, files: files, sums: sums, latest: true)
    }

    func upgrade(provenance: (([URL]) throws -> Provenance.Outcome)? = { _ in .unchecked("not in tests") }, env extra: [String: String] = [:],
                 ended: (() -> Void)? = nil) -> PosixUpgrade {
        let env = self.env.merging(extra) { $1 }
        return PosixUpgrade(download: ReleaseDownload(place: releases.place, target: target), env: env,
                            provenance: provenance ?? { try Provenance.check($0, env: env) }, beforeReplacing: ended ?? {})
    }

    func installed() -> (program: String?, version: String?, vault: String?) {
        func read(_ path: String) -> String? { try? String(contentsOf: prefix.appendingPathComponent(path), encoding: .utf8) }
        return (read("bin/xless"), read("share/xless/VERSION"), read("share/xless/vault/secrets.vault"))
    }

    var leftovers: [String] {
        let share = (try? FileManager.default.contentsOfDirectory(atPath: prefix.appendingPathComponent("share").path)) ?? []
        let bin = (try? FileManager.default.contentsOfDirectory(atPath: prefix.appendingPathComponent("bin").path)) ?? []
        return (share.filter { $0 != "xless" } + bin.filter { $0 != "xless" }).sorted()
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

@Test func theReleasesOwnInstallShUpgradesTheInstallAndKeepsTheSecretStore() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    try f.release("1.1.0")
    var ended = false
    let said = Said()
    try await f.upgrade(ended: { ended = true }).install("1.1.0", into: SelfInstall(prefix: f.prefix), say: said.add)
    let now = f.installed()
    #expect(now.program == "#!/bin/sh\necho 1.1.0\n")
    #expect(now.version == "1.1.0\n")
    #expect(now.vault == "sealed")
    #expect(ended)
    #expect(f.leftovers.isEmpty)
    #expect(said.text.contains("the provenance attestations were not (not in tests)"))
}

@Test func aDownloadThatIsNotTheOneListedReplacesNothing() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    try f.release("1.1.0", sums: [f.target.package("1.1.0"): String(repeating: "0", count: 64)])
    var ended = false
    await #expect(throws: XlessError.self) { try await f.upgrade(ended: { ended = true }).install("1.1.0", into: SelfInstall(prefix: f.prefix), say: { _ in }) }
    #expect(f.installed().version == "1.0.0\n")
    #expect(!ended)

    try f.release("1.2.0", sums: ["install.sh": String(repeating: "0", count: 64)])
    await #expect(throws: XlessError.self) { try await f.upgrade().install("1.2.0", into: SelfInstall(prefix: f.prefix), say: { _ in }) }
    #expect(f.installed().version == "1.0.0\n")
}

@Test func aReleaseWithoutAListedInstallShIsInstalledWithTheLine() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    try f.release("1.1.0", installSh: false)
    do {
        try await f.upgrade().install("1.1.0", into: SelfInstall(prefix: f.prefix), say: { _ in })
        Issue.record("installed without install.sh")
    } catch let error as XlessError {
        #expect(error.cause.contains("does not list install.sh"))
        #expect(error.fix.contains("XLESS_VERSION=1.1.0"))
    }
    #expect(f.installed().version == "1.0.0\n")
}

@Test func aFailureInTheMiddleOfTheSwapPutsThePreviousXlessBack() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    // install.sh stops after it swapped share/xless: the release has a vault of its own, and the secret store must stay.
    try f.release("1.1.0", ownVault: true)
    await #expect(throws: XlessError.self) { try await f.upgrade().install("1.1.0", into: SelfInstall(prefix: f.prefix), say: { _ in }) }
    let now = f.installed()
    #expect(now.program == "#!/bin/sh\necho 1.0.0\n")
    #expect(now.version == "1.0.0\n")
    #expect(now.vault == "sealed")
    #expect(f.leftovers.isEmpty)
}

/// A gh that says what `answers` says of `auth` and `attestation`, and records what it was asked.
private func fakeGh(_ f: Fixture, auth: Int32, verify: Int32) throws -> URL {
    let bin = f.dir.appendingPathComponent("gh-bin")
    let log = f.dir.appendingPathComponent("gh.log")
    try Fixture.write("""
        #!/bin/sh
        echo "$*" >> '\(log.path)'
        case "$1" in auth) exit \(auth) ;; attestation) echo "no attestation matched" >&2; exit \(verify) ;; esac
        exit 2

        """, bin.appendingPathComponent("gh"), executable: true)
    return bin
}

@Test func aProvenanceAttestationThatDoesNotHoldStopsTheUpgrade() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    try f.release("1.1.0")
    let gh = try fakeGh(f, auth: 0, verify: 1)
    let upgrade = f.upgrade(provenance: nil, env: ["PATH": "\(gh.path):\(f.env["PATH"]!)"])
    do {
        try await upgrade.install("1.1.0", into: SelfInstall(prefix: f.prefix), say: { _ in })
        Issue.record("installed with a bad attestation")
    } catch let error as XlessError {
        #expect(error.cause.contains("provenance attestation of \(f.target.package("1.1.0")) does not check out"))
    }
    #expect(f.installed().version == "1.0.0\n")
    let asked = (try? String(contentsOf: f.dir.appendingPathComponent("gh.log"), encoding: .utf8)) ?? ""
    #expect(asked.contains("attestation verify"))
    #expect(asked.contains("--repo fmsouza/xless --signer-workflow fmsouza/xless/.github/workflows/release.yml"))
}

@Test func provenanceIsCheckedWithGhWhenItCanBe() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    let file = f.dir.appendingPathComponent("file")
    try Fixture.write("x", file)
    #expect(try Provenance.check([file], env: f.env) == .unchecked("needs gh, the GitHub CLI, which is not installed"))
    let out = try fakeGh(f, auth: 1, verify: 0)
    #expect(try Provenance.check([file], env: ["PATH": "\(out.path):/usr/bin:/bin"]) == .unchecked("gh is not signed in: gh auth login"))
    try FileManager.default.removeItem(at: out)
    let good = try fakeGh(f, auth: 0, verify: 0)
    #expect(try Provenance.check([file], env: ["PATH": "\(good.path):/usr/bin:/bin"]) == .verified)
}
