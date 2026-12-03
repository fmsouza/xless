import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import XlessASC
@testable import XlessCore
@testable import xless

// `xless upgrade` and the newer-release notice, against releases laid out on disk (`file://`, as XLESS_RELEASE_BASE) and fake
// transports: nothing here reaches GitHub. The Linux and macOS install itself (the release's install.sh) is PosixUpgradeTests.

private func scratch() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-upgrade-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func write(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

private func sha(_ data: Data) throws -> String {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("f")
    try data.write(to: file)
    return try ReleaseDownload.sha256(of: file)
}

/// A zip as scripts/windows-package.py makes one: files only, stored or deflated.
enum TestZip {
    struct Entry { let name: String; let data: Data; let method: UInt16; let crc: UInt32; let size: Int }

    static func stored(_ name: String, _ text: String) -> Entry {
        let data = Data(text.utf8)
        return Entry(name: name, data: data, method: 0, crc: CRC32.checksum(data), size: data.count)
    }

    /// "xless 1.1.0 windows\n" twenty times, deflated (zlib, level 9, raw).
    static let deflatedText = String(repeating: "xless 1.1.0 windows\n", count: 20)
    static func deflated(_ name: String) -> Entry {
        let hex = "abc8492d2e5630d433d4335028cfcc4bc92f2fe6aa18151b303100"
        let bytes = stride(from: 0, to: hex.count, by: 2).map { i -> UInt8 in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
        return Entry(name: name, data: Data(bytes), method: 8, crc: 0x301A_3259, size: 400)
    }

    static func make(_ entries: [Entry]) -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int, _ d: inout Data) { d += [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int, _ d: inout Data) { u16(v & 0xFFFF, &d); u16(v >> 16 & 0xFFFF, &d) }
        for e in entries {
            let offset = out.count
            let name = Data(e.name.utf8)
            u32(0x0403_4B50, &out); u16(20, &out); u16(0, &out); u16(Int(e.method), &out); u16(0, &out); u16(0x21, &out)
            u32(Int(e.crc), &out); u32(e.data.count, &out); u32(e.size, &out); u16(name.count, &out); u16(0, &out)
            out += name; out += e.data
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(Int(e.method), &central); u16(0, &central); u16(0x21, &central)
            u32(Int(e.crc), &central); u32(e.data.count, &central); u32(e.size, &central); u16(name.count, &central); u16(0, &central); u16(0, &central)
            u16(0, &central); u16(0, &central); u32(0, &central); u32(offset, &central)
            central += name
        }
        let start = out.count
        out += central
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(central.count, &out); u32(start, &out); u16(0, &out)
        return out
    }
}

/// A release base on disk: `download/v<version>/` with SHA256SUMS of what is put there, and `latest/download/`.
struct TestReleases {
    let root: URL
    var base: String { "file://\(root.path)" }
    var place: ReleasePlace { try! ReleasePlace(env: [ReleasePlace.variable: base]) }

    /// Puts `files` (name → content) into the release, and their sums into its SHA256SUMS (`sums` overrides one).
    func add(_ version: String, files: [String: Data], sums: [String: String] = [:], unlisted: Set<String> = [], latest: Bool = false) throws {
        let dir = root.appendingPathComponent("download/v\(version)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var lines: [String] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            try data.write(to: dir.appendingPathComponent(name))
            if !unlisted.contains(name) { lines.append("\(try sums[name] ?? sha(data))  \(name)") }
        }
        try write(lines.joined(separator: "\n") + "\n", dir.appendingPathComponent("SHA256SUMS"))
        if latest {
            let latestDir = root.appendingPathComponent("latest/download")
            try? FileManager.default.removeItem(at: latestDir)
            try FileManager.default.createDirectory(at: latestDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: dir, to: latestDir)
        }
    }
}

// MARK: - The releases' files

@Test func sha256sumsAreReadAsTheInstallersReadThem() {
    let a = String(repeating: "a", count: 64), b = String(repeating: "B", count: 64)
    let text = "\(a)  xless-1.4.0-linux-x86_64.tar.gz\n\(b) *xless-1.4.0-windows-x86_64.zip\nnot a line\n\(a)  install.sh\r\n"
    let sums = ReleaseSums.parse(text)
    #expect(sums == ["xless-1.4.0-linux-x86_64.tar.gz": a, "xless-1.4.0-windows-x86_64.zip": b.lowercased(), "install.sh": a])
    #expect(ReleaseSums.version(in: sums, for: ReleaseTarget(os: "linux", arch: "x86_64")) == "1.4.0")
    #expect(ReleaseSums.version(in: sums, for: ReleaseTarget(os: "windows", arch: "x86_64")) == "1.4.0")
    #expect(ReleaseSums.version(in: sums, for: ReleaseTarget(os: "macos", arch: "arm64")) == nil)
    #expect(ReleaseSums.version(in: ["xless-1.4.0-rc1-linux-x86_64.tar.gz": a], for: ReleaseTarget(os: "linux", arch: "x86_64")) == nil)
}

@Test func versionsAreThoseOfReleases() {
    #expect(ReleaseVersion.normalized("v1.2.3") == "1.2.3")
    #expect(ReleaseVersion.normalized("1.2.3") == "1.2.3")
    for bad in ["1.2", "latest", "1.2.3-rc.1", "../1.2.3", "v", ""] { #expect(ReleaseVersion.normalized(bad) == nil) }
    #expect(Upgrade.isNewer("1.10.0", than: "1.9.9"))
    #expect(!Upgrade.isNewer("1.9.9", than: "1.10.0"))
    #expect(!Upgrade.isNewer("1.2.3", than: "1.2.3"))
    #expect(!Upgrade.isNewer("1.2.3", than: XlessVersion.development))
}

@Test func theReleaseBaseIsHTTPSOrADirectory() throws {
    #expect(try ReleasePlace(env: [:]).base == "https://github.com/fmsouza/xless/releases")
    #expect(try ReleasePlace(env: [ReleasePlace.variable: "https://example.test/rel//"]).base == "https://example.test/rel")
    #expect(try ReleasePlace(env: [:]).notes("1.2.3") == "https://github.com/fmsouza/xless/releases/tag/v1.2.3")
    #expect(throws: XlessError.self) { try ReleasePlace(env: [ReleasePlace.variable: "http://example.test/rel"]) }
}

private final class ReleaseTransport: HTTPTransport, @unchecked Sendable {
    let status: Int, body: Data
    private let lock = NSLock()
    private var seen: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { seen } }
    init(_ status: Int, _ body: String) { self.status = status; self.body = Data(body.utf8) }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { seen.append(request) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func aLookupSendsNothingOfTheUser() async throws {
    let line = "\(String(repeating: "c", count: 64))  xless-2.0.0-linux-arm64.tar.gz\n"
    let transport = ReleaseTransport(200, line)
    let download = ReleaseDownload(place: try ReleasePlace(env: [:]), target: ReleaseTarget(os: "linux", arch: "arm64"), fetcher: ReleaseFetcher(transport: transport))
    #expect(try await download.latest() == "2.0.0")
    let request = try #require(transport.requests.first)
    #expect(request.url?.absoluteString == "https://github.com/fmsouza/xless/releases/latest/download/SHA256SUMS")
    #expect(request.httpMethod ?? "GET" == "GET")
    #expect(request.allHTTPHeaderFields == ["User-Agent": "xless"])
}

@Test func aMissingReleaseOrAFileTooLargeIsAnError() async throws {
    let missing = ReleaseDownload(place: try ReleasePlace(env: [:]), target: .here, fetcher: ReleaseFetcher(transport: ReleaseTransport(404, "")))
    await #expect(throws: XlessError.self) { _ = try await missing.sums(of: "9.9.9") }
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let large = ReleaseFetcher(transport: ReleaseTransport(200, String(repeating: "x", count: 100)))
    await #expect(throws: XlessError.self) { try await large.download("https://example.test/f", to: dir.appendingPathComponent("f"), limit: 10) }
}

@Test func aFileIsUsedOnlyWhenItIsTheOneListed() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let releases = TestReleases(root: dir.appendingPathComponent("rel"))
    try releases.add("1.1.0", files: ["install.sh": Data("echo\n".utf8), "other": Data("x".utf8)], sums: ["install.sh": String(repeating: "0", count: 64)],
                     unlisted: ["other"])
    let download = ReleaseDownload(place: releases.place, target: .here)
    let (_, sums) = try await download.sums(of: "1.1.0")
    let into = dir.appendingPathComponent("into")
    try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
    await #expect(throws: XlessError.self) { _ = try await download.fetch("install.sh", of: "1.1.0", sums: sums, into: into) }
    #expect(!FileManager.default.fileExists(atPath: into.appendingPathComponent("install.sh").path))
    await #expect(throws: XlessError.self) { _ = try await download.fetch("other", of: "1.1.0", sums: sums, into: into) }
}

// MARK: - What is upgraded

private func installed(_ dir: URL, version: String, windows: Bool = false) throws -> URL {
    let exe = dir.appendingPathComponent(windows ? "bin/xless.exe" : "bin/xless")
    try write("old program", exe)
    try write("\(version)\n", dir.appendingPathComponent("share/xless/VERSION"))
    return exe
}

@Test func onlyAnInstallOfAReleaseIsUpgraded() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let exe = try installed(dir.appendingPathComponent("prefix"), version: "1.0.0")
    let facts = SelfInstall.Facts(executable: exe, version: "1.0.0", windows: false, programs: nil, user: 501, owner: { _ in 501 })
    #expect(try SelfInstall.locate(facts).prefix.path == dir.appendingPathComponent("prefix").path)

    func refused(_ change: (inout SelfInstall.Facts) -> Void, saying words: String) {
        var f = facts
        change(&f)
        do {
            _ = try SelfInstall.locate(f)
            Issue.record("not refused: \(words)")
        } catch let error as XlessError {
            #expect(error.stage == .upgrade)
            #expect("\(error.cause) — \(error.fix)".contains(words), "\(error)")
        } catch { Issue.record("\(error)") }
    }
    refused({ $0.version = XlessVersion.development }, saying: "build from source")
    refused({ $0.version = "1.1.0" }, saying: "is from xless 1.0.0")
    refused({ $0.isWritable = { _ in false } }, saying: "not writable")
    refused({ $0.user = 0 }, saying: "without sudo")
    refused({ $0.executable = dir.appendingPathComponent("elsewhere/xless") }, saying: "install line")

    let brew = try installed(dir.appendingPathComponent("homebrew/Cellar/xless/1.0.0"), version: "1.0.0")
    refused({ $0.executable = brew }, saying: "brew upgrade xless")
}

@Test func onWindowsOnlyTheInstallOfInstallPs1IsUpgraded() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let programs = dir.appendingPathComponent("Programs")
    let exe = try installed(programs.appendingPathComponent("xless"), version: "1.0.0", windows: true)
    let facts = SelfInstall.Facts(executable: exe, version: "1.0.0", windows: true, programs: programs, user: nil)
    #expect(try SelfInstall.locate(facts).prefix.path == programs.appendingPathComponent("xless").path)
    var other = facts
    other.programs = dir.appendingPathComponent("Elsewhere")
    #expect(throws: XlessError.self) { try SelfInstall.locate(other) }
    var elevated = facts
    elevated.elevated = true
    #expect(throws: XlessError.self) { try SelfInstall.locate(elevated) }
}

private func choose(_ current: String, latest: String, requested: String? = nil) async throws -> Upgrade.Choice {
    let upgrade = Upgrade(current: current, download: ReleaseDownload(place: try ReleasePlace(env: [:]), target: .here))
    return try await upgrade.choose(requested: requested, latest: { latest })
}

@Test func anOlderReleaseOnlyWhenItIsNamed() async throws {
    #expect(try await choose("1.0.0", latest: "1.1.0") == .install("1.1.0", older: false))
    #expect(try await choose("1.1.0", latest: "1.1.0") == .nothing("xless 1.1.0 is installed already, the latest release"))
    guard case .nothing = try await choose("1.2.0", latest: "1.1.0") else { Issue.record("went back to the latest without being asked"); return }
    #expect(try await choose("1.2.0", latest: "1.3.0", requested: "v1.1.0") == .install("1.1.0", older: true))
    #expect(try await choose("1.2.0", latest: "1.3.0", requested: "1.2.5") == .install("1.2.5", older: false))
    await #expect(throws: XlessError.self) { _ = try await choose("1.2.0", latest: "1.3.0", requested: "latest-ish") }
}

@Test func theCommandTakesItsOptions() throws {
    let parsed = try Xless.parseAsRoot(["upgrade", "--version", "1.2.3", "--yes"])
    let command = try #require(parsed as? UpgradeCommand)
    #expect(command.version == "1.2.3")
    #expect(command.confirmation.yes)
    #expect((try Xless.parseAsRoot(["upgrade", "--check", "--json"]) as? UpgradeCommand)?.json == true)
    #expect(throws: (any Error).self) { _ = try Xless.parseAsRoot(["upgrade", "--json"]) }
    #expect(throws: (any Error).self) { _ = try Xless.parseAsRoot(["upgrade", "--check", "--version", "1.2.3"]) }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ line: String) { lock.withLock { all.append(line) } }
    var text: String { lock.withLock { all.joined(separator: "\n") } }
}

@Test func checkSaysWhetherANewerReleaseIsOut() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let releases = TestReleases(root: dir.appendingPathComponent("rel"))
    let target = ReleaseTarget(os: "linux", arch: "x86_64")
    try releases.add("1.1.0", files: [target.package("1.1.0"): Data("p".utf8)], latest: true)
    let lines = Lines()
    var run = UpgradeRun(current: "1.0.0", download: ReleaseDownload(place: releases.place, target: target), facts: { fatalError() },
                         confirm: { _ in Issue.record("asked"); return false }, install: { _, _, _ in Issue.record("installed") }, say: lines.add)
    #expect(try await run.check(json: true))
    let json = try JSONDecoder().decode(Upgrade.Check.self, from: Data(lines.text.utf8))
    #expect(json == Upgrade.Check(installed: "1.0.0", latest: "1.1.0", newer: true, notes: "\(releases.base)/tag/v1.1.0"))
    run.current = "1.1.0"
    #expect(try await !run.check(json: false))
    #expect(lines.text.contains("this xless is up to date"))
}

@Test func anUpgradeAsksFirstAndInstallsWhatWasChosen() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let releases = TestReleases(root: dir.appendingPathComponent("rel"))
    let target = ReleaseTarget(os: "linux", arch: "x86_64")
    try releases.add("1.1.0", files: [target.package("1.1.0"): Data("p".utf8)], latest: true)
    let exe = try installed(dir.appendingPathComponent("prefix"), version: "1.0.0")
    let facts = SelfInstall.Facts(executable: exe, version: "1.0.0", windows: false, programs: nil, user: nil)
    let lines = Lines(), asked = Lines(), installs = Lines()
    var answer = false
    var run = UpgradeRun(current: "1.0.0", download: ReleaseDownload(place: releases.place, target: target), facts: { facts },
                         confirm: { asked.add($0); return answer }, install: { version, place, _ in installs.add("\(version) \(place.prefix.lastPathComponent)") },
                         say: lines.add)
    try await run.upgrade(requested: nil)
    #expect(asked.text == "Upgrade to xless 1.1.0?")
    #expect(installs.text.isEmpty)
    #expect(lines.text.contains("nothing was changed"))
    answer = true
    run.confirm = { asked.add($0); return answer }
    try await run.upgrade(requested: nil)
    #expect(installs.text == "1.1.0 prefix")
    #expect(lines.text.contains("xless 1.0.0 → 1.1.0"))
    #expect(lines.text.contains("release notes: \(releases.base)/tag/v1.1.0"))
    #expect(lines.text.contains("xless clean --old"))

    // An older one, named: said what it means for the secret store, and asked as such.
    try await run.upgrade(requested: "0.9.0")
    #expect(asked.text.hasSuffix("Install the older xless 0.9.0?"))
    #expect(lines.text.contains("store-format-and-older-xless-releases"))
}

@Test func withoutInputAnUpgradeIsNotConfirmedUnlessYesIsGiven() throws {
    let download = ReleaseDownload(place: try ReleasePlace(env: [:]), target: .here)
    let error = #expect(throws: XlessError.self) {
        try InputGate.$forced.withValue(true) { _ = try UpgradeRun.live(download: download, env: [:], yes: false).confirm("Upgrade to xless 1.1.0?") }
    }
    #expect(error?.stage == .input)
    #expect(error?.cause.contains("upgrading xless") == true)
    #expect(error?.fix == "re-run with --yes")
    #expect(try InputGate.$forced.withValue(true) { try UpgradeRun.live(download: download, env: [:], yes: true).confirm("Upgrade to xless 1.1.0?") })
}

// MARK: - Windows: install.ps1's steps, in xless

@Test func theZipOfAReleaseIsUnpackedAsInstallPs1UnpacksIt() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let top = "xless-1.1.0-windows-x86_64"
    let zip = dir.appendingPathComponent("p.zip")
    try TestZip.make([TestZip.stored("\(top)/bin/xless.exe", "program"), TestZip.deflated("\(top)/share/xless/notes.txt"),
                      TestZip.stored("\(top)/share/xless/VERSION", "1.1.0\n")]).write(to: zip)
    try ReleaseZip.extract(zip, top: top, into: dir.appendingPathComponent("out"))
    #expect(read(dir.appendingPathComponent("out/bin/xless.exe")) == "program")
    #expect(read(dir.appendingPathComponent("out/share/xless/notes.txt")) == TestZip.deflatedText)

    func refused(_ entries: [TestZip.Entry]) {
        let out = dir.appendingPathComponent("refused-\(UUID().uuidString)")
        #expect(throws: XlessError.self) {
            try TestZip.make(entries).write(to: zip)
            try ReleaseZip.extract(zip, top: top, into: out)
        }
    }
    refused([TestZip.stored("\(top)/../evil.exe", "x")])
    refused([TestZip.stored("\(top)/bin/./xless.exe", "x")])
    refused([TestZip.stored("other/bin/xless.exe", "x")])
    refused([TestZip.stored("\(top)/bin/", "")])
    refused([TestZip.stored("\(top)/bin/a.dll", "x"), TestZip.stored("\(top)/BIN/A.dll", "x")])
    let corrupt = TestZip.stored("\(top)/bin/xless.exe", "program")
    refused([TestZip.Entry(name: corrupt.name, data: corrupt.data, method: 0, crc: corrupt.crc ^ 1, size: corrupt.size)])
    let deflated = TestZip.deflated("\(top)/x.txt")
    refused([TestZip.Entry(name: deflated.name, data: deflated.data, method: 8, crc: deflated.crc ^ 1, size: deflated.size)])
    #expect(throws: XlessError.self) {
        try TestZip.make([TestZip.stored("\(top)/big", String(repeating: "x", count: 100))]).write(to: zip)
        try ReleaseZip.extract(zip, top: top, into: dir.appendingPathComponent("big"), limit: 10)
    }
}

/// %LOCALAPPDATA%\Programs\xless of 1.0.0, with a file that 1.1.0 no longer has.
private func windowsInstall(_ root: URL) throws {
    try write("old program", root.appendingPathComponent("bin/xless.exe"))
    try write("old library", root.appendingPathComponent("bin/gone.dll"))
    try write("1.0.0\n", root.appendingPathComponent("share/xless/VERSION"))
    try write("licence", root.appendingPathComponent("LICENSE"))
}

private func windowsRelease(_ releases: TestReleases, _ version: String, sums: [String: String] = [:]) throws {
    let top = "xless-\(version)-windows-x86_64"
    let zip = TestZip.make([TestZip.stored("\(top)/bin/xless.exe", "program \(version)"), TestZip.stored("\(top)/bin/swiftCore.dll", "runtime"),
                            TestZip.stored("\(top)/share/xless/VERSION", "\(version)\n"), TestZip.stored("\(top)/LICENSE", "licence")])
    try releases.add(version, files: ["\(top).zip": zip, "install.ps1": Data("# ps\n".utf8)], sums: sums, latest: true)
}

@Test func onWindowsTheProgramIsReplacedFileByFile() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Programs/xless")
    try windowsInstall(root)
    let releases = TestReleases(root: dir.appendingPathComponent("rel"))
    try windowsRelease(releases, "1.1.0")
    // Not the process's own Ctrl-C hold (xless_interrupt_begin/end on Windows): it is one for the whole process, and another
    // test of this process waits on it at the same time (BuildCommandTests' ctrlCCancelsTheWaitWhichOnlyRead).
    let held = Lookups()
    let upgrade = WindowsUpgrade(download: ReleaseDownload(place: releases.place, target: ReleaseTarget(os: "windows", arch: "x86_64")),
                                 holdingInterrupts: { held.add(); try $0() })
    let lines = Lines()
    try await upgrade.install("1.1.0", into: SelfInstall(prefix: root), say: lines.add)
    #expect(held.count == 1) // the swap, with Ctrl-C held
    #expect(read(root.appendingPathComponent("bin/xless.exe")) == "program 1.1.0")
    #expect(read(root.appendingPathComponent("bin/swiftCore.dll")) == "runtime")
    #expect(read(root.appendingPathComponent("share/xless/VERSION")) == "1.1.0\n")
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("bin/gone.dll").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["LICENSE", "bin", "share"])
    #expect(lines.text.contains("provenance attestation was not checked"))
}

@Test func onWindowsAFailedUpgradeLeavesThePreviousXless() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Programs/xless")
    try windowsInstall(root)
    let before = try TreeSwap.files(in: root, skippingReserved: true).map { ($0, read(root.appendingPathComponent($0))) }
    func unchanged() throws {
        let now = try TreeSwap.files(in: root, skippingReserved: true).map { ($0, read(root.appendingPathComponent($0))) }
        #expect(now.map(\.0) == before.map(\.0))
        #expect(now.map(\.1) == before.map(\.1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".xless-") }.isEmpty)
    }
    let releases = TestReleases(root: dir.appendingPathComponent("rel"))
    let target = ReleaseTarget(os: "windows", arch: "x86_64")

    // A zip that is not the one SHA256SUMS lists.
    try windowsRelease(releases, "1.1.0", sums: [target.package("1.1.0"): String(repeating: "0", count: 64)])
    let upgrade = WindowsUpgrade(download: ReleaseDownload(place: releases.place, target: target), holdingInterrupts: { try $0() })
    await #expect(throws: XlessError.self) { try await upgrade.install("1.1.0", into: SelfInstall(prefix: root), say: { _ in }) }
    try unchanged()

    // A failure in the middle of the swap (a file in use, a full disk): what was moved goes back.
    let swapDir = dir.appendingPathComponent("swap")
    try FileManager.default.createDirectory(at: swapDir, withIntermediateDirectories: true)
    let new = swapDir.appendingPathComponent("new")
    try write("program 1.2.0", new.appendingPathComponent("bin/xless.exe"))
    try write("runtime", new.appendingPathComponent("bin/swiftCore.dll"))
    try write("1.2.0\n", new.appendingPathComponent("share/xless/VERSION"))
    var moves = 0
    #expect(throws: XlessError.self) {
        try TreeSwap.replace(root, with: new, keepingOldIn: root.appendingPathComponent(".xless-old.test")) { from, to in
            moves += 1
            if moves == 6 { throw CocoaError(.fileWriteOutOfSpace) }
            try FileManager.default.moveItem(at: from, to: to)
        }
    }
    try? FileManager.default.removeItem(at: root.appendingPathComponent(".xless-old.test"))
    try unchanged()
}

@Test func whatAnUpgradeLeftGoesAtTheNextStart() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("xless")
    try windowsInstall(root)
    try write("x", root.appendingPathComponent(".xless-old.abc/bin/xless.exe"))
    try write("x", root.appendingPathComponent(".xless-new.recent/package.zip"))
    WindowsUpgrade.removeLeftovers(executable: root.appendingPathComponent("bin/xless.exe"))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".xless-old.abc").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".xless-new.recent").path)) // may be an upgrade that runs
    TreeSwap.removeLeftovers(in: root, now: Date().addingTimeInterval(2 * 86400))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".xless-new.recent").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("bin/xless.exe").path))
}

// MARK: - The newer-release notice

private func noticeIsOn(_ env: [String: String] = [:], arguments: [String] = ["xless", "auth", "status"], noInput: Bool = false,
                        current: String = "1.0.0", interactive: Bool = true, config: @escaping () throws -> Bool = { true }) -> Bool {
    UpdateNotice.isOn(env: env, arguments: arguments, noInput: noInput, current: current, interactive: interactive, configAllows: config)
}

@Test func theNoticeIsOnlyForAPersonAtATerminal() {
    #expect(noticeIsOn())
    #expect(!noticeIsOn(interactive: false))
    #expect(!noticeIsOn(noInput: true))
    #expect(!noticeIsOn(["XLESS_NO_INPUT": "1"]))
    #expect(!noticeIsOn(["CI": "true"]))
    #expect(!noticeIsOn(["GITHUB_ACTIONS": "true"]))
    #expect(noticeIsOn(["CI": "false"]))
    #expect(!noticeIsOn(["XLESS_NO_UPDATE_CHECK": "1"]))
    #expect(!noticeIsOn(["XLESS_NO_SECRET_STORE": "1"]))
    #expect(!noticeIsOn(config: { false }))
    #expect(!noticeIsOn(config: { throw XlessError(.config, "bad", fix: "") }))
    #expect(!noticeIsOn(current: XlessVersion.development))
    #expect(!noticeIsOn(arguments: ["xless", "upgrade", "--check"]))
}

@Test func configYmlTurnsTheNoticeOff() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = ["XDG_CONFIG_HOME": dir.path, "HOME": dir.path]
    #expect(try UserConfig.checksForUpdates(env: env))
    try write("update: { check: never }\n", dir.appendingPathComponent("xless/config.yml"))
    #expect(try !UserConfig.checksForUpdates(env: env))
    try write("update: { check: daily }\n", dir.appendingPathComponent("xless/config.yml"))
    #expect(try UserConfig.checksForUpdates(env: env))
    try write("update: { check: weekly }\n", dir.appendingPathComponent("xless/config.yml"))
    #expect(throws: XlessError.self) { try UserConfig.checksForUpdates(env: env) }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 2_000_000_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

private final class Lookups: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}

@Test func theNoticeIsGivenAtMostOnceADayAndLooksUpAtMostOnceADay() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("cache/xless/update-check.json")
    let clock = Clock(), lookups = Lookups(), lines = Lines()
    func notice(_ answer: String?) async -> UpdateNotice {
        let notice = UpdateNotice(file: file, current: "1.0.0", clock: { clock.now }) {
            lookups.add()
            guard let answer else { throw URLError(.notConnectedToInternet) }
            return answer
        }
        await notice.settle()
        return notice
    }
    await notice("1.1.0").end(write: lines.add)
    #expect(lookups.count == 1)
    #expect(lines.text == "xless 1.1.0 is out (you have 1.0.0): xless upgrade")
    clock.advance(3600)
    await notice("1.2.0").end(write: lines.add)
    #expect(lookups.count == 1) // looked up an hour ago
    #expect(lines.text == "xless 1.1.0 is out (you have 1.0.0): xless upgrade") // told an hour ago
    clock.advance(86400)
    await notice("1.2.0").end(write: lines.add)
    #expect(lookups.count == 2)
    #expect(lines.text.hasSuffix("xless 1.2.0 is out (you have 1.0.0): xless upgrade"))
}

@Test func offlineTheNoticeFailsNothingAndTriesOnceADay() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("update-check.json")
    let clock = Clock(), lookups = Lookups(), lines = Lines()
    for _ in 0..<3 {
        let notice = UpdateNotice(file: file, current: "1.0.0", clock: { clock.now }) {
            lookups.add()
            throw URLError(.notConnectedToInternet)
        }
        await notice.settle()
        notice.end(write: lines.add)
        clock.advance(60)
    }
    #expect(lookups.count == 1)
    #expect(lines.text.isEmpty)
    // And an unreachable release base, for real: no throw, no line.
    let real = UpdateNotice(file: dir.appendingPathComponent("other.json"), current: "1.0.0") {
        try await ReleaseDownload(place: try ReleasePlace(env: [ReleasePlace.variable: "file://\(dir.path)/none"]), target: .here).latest()
    }
    await real.settle()
    real.end(write: lines.add)
    #expect(lines.text.isEmpty)
    #expect(real.stored.checked != nil)
}

@Test func aNewerXlessThanTheLatestIsToldNothing() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lines = Lines()
    let notice = UpdateNotice(file: dir.appendingPathComponent("u.json"), current: "2.0.0") { "1.9.0" }
    await notice.settle()
    notice.end(write: lines.add)
    #expect(lines.text.isEmpty)
}
