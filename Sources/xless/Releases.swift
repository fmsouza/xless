import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XlessASC
import XlessCore

// xless's releases as scripts/install.sh and scripts/install.ps1 read them: a release base (XLESS_RELEASE_BASE), its
// `latest/download/SHA256SUMS` naming the latest release's packages, and `download/v<version>/<file>` for each file of a
// release. `xless upgrade` and the newer-release notice read the same files, the same way (docs/install.md#upgrade).

/// Where the releases are.
struct ReleasePlace: Sendable, Equatable {
    static let variable = "XLESS_RELEASE_BASE"
    static let github = "https://github.com/fmsouza/xless/releases"

    /// No trailing slash: `https://…/releases`, or `file://<directory>` laid out the same way (tests, a local release).
    let base: String

    init(env: [String: String]) throws {
        var base = env.variable(Self.variable).flatMap { $0.isEmpty ? nil : $0 } ?? Self.github
        while base.hasSuffix("/") { base.removeLast() }
        guard base.hasPrefix("https://") || base.hasPrefix("file://") else {
            throw XlessError(.upgrade, "\(Self.variable) is \(base), which is neither https:// nor file://",
                             fix: "unset it, or point it at a release base over https")
        }
        self.base = base
    }

    var latestSums: String { "\(base)/latest/download/SHA256SUMS" }
    func file(_ name: String, of version: String) -> String { "\(base)/download/v\(version)/\(name)" }
    /// The release's page, with its notes.
    func notes(_ version: String) -> String { "\(base)/tag/v\(version)" }
}

/// The package of a release that this system installs, and its installer.
struct ReleaseTarget: Sendable, Equatable {
    /// linux, macos or windows, as the packages are named.
    let os: String
    /// x86_64 or arm64.
    let arch: String

    var isWindows: Bool { os == "windows" }
    func package(_ version: String) -> String { "xless-\(version)-\(os)-\(arch).\(isWindows ? "zip" : "tar.gz")" }
    /// The top directory inside the package.
    func top(_ version: String) -> String { "xless-\(version)-\(os)-\(arch)" }
    var installer: String { isWindows ? "install.ps1" : "install.sh" }
    /// What scripts/install.sh calls the system and the machine (XLESS_UNAME_S, XLESS_UNAME_M), so that it picks this package.
    var uname: (system: String, machine: String) { (os == "macos" ? "Darwin" : "Linux", arch) }

    /// This system's, as the installers pick it: on a Mac with Apple silicon the arm64 one also for an xless that Rosetta
    /// translates; on Windows the x64 one (Windows on ARM runs it under emulation).
    static var here: ReleaseTarget {
        #if os(Windows)
        return ReleaseTarget(os: "windows", arch: "x86_64")
        #elseif os(macOS)
        #if arch(arm64)
        let apple = true
        #else
        var arm: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let apple = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        #endif
        return ReleaseTarget(os: "macos", arch: apple ? "arm64" : "x86_64")
        #else
        #if arch(arm64)
        return ReleaseTarget(os: "linux", arch: "arm64")
        #else
        return ReleaseTarget(os: "linux", arch: "x86_64")
        #endif
        #endif
    }
}

/// A release's version: `x.y.z`, as the releases are numbered (scripts/next-version.sh).
enum ReleaseVersion {
    static func parse(_ text: String) -> DottedVersion? {
        guard text.wholeMatch(of: /[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}/) != nil else { return nil }
        return DottedVersion(text)
    }

    /// `v1.2.3` or `1.2.3`, as the installers take XLESS_VERSION; nil for anything else.
    static func normalized(_ text: String) -> String? {
        let bare = text.hasPrefix("v") ? String(text.dropFirst()) : text
        return parse(bare) == nil ? nil : bare
    }
}

/// SHA256SUMS: `<sha256>  <name>` per line (sha256sum's format; `*<name>` in binary mode).
enum ReleaseSums {
    /// name → lower-case sum. Lines of another shape are skipped, as the installers skip them.
    static func parse(_ text: String) -> [String: String] {
        var sums: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /([0-9a-fA-F]{64}) [ *]([A-Za-z0-9._+-]+)/) else { continue }
            sums[String(match.2)] = match.1.lowercased()
        }
        return sums
    }

    /// The version of the release whose SHA256SUMS this is, from the name of `target`'s package in it.
    static func version(in sums: [String: String], for target: ReleaseTarget) -> String? {
        let suffix = "-\(target.os)-\(target.arch).\(target.isWindows ? "zip" : "tar.gz")"
        return sums.keys.sorted().lazy.compactMap { name -> String? in
            guard name.hasPrefix("xless-"), name.hasSuffix(suffix) else { return nil }
            let version = String(name.dropFirst("xless-".count).dropLast(suffix.count))
            return ReleaseVersion.parse(version) == nil ? nil : version
        }.first
    }
}

/// The files of the releases: over HTTPS, or from a `file://` base.
protocol ReleaseFetching: Sendable {
    /// The file at `url` into `file` (which must not exist), at most `limit` bytes.
    func download(_ url: String, to file: URL, limit: Int) async throws
}

extension ReleaseFetching {
    /// A small text file (SHA256SUMS).
    func text(_ url: String, limit: Int = 1 << 20) async throws -> String {
        let tmp = Files.temporary.appendingPathComponent("xless-release-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await download(url, to: tmp, limit: limit)
        guard let text = String(data: try Data(contentsOf: tmp), encoding: .utf8) else {
            throw XlessError(.upgrade, "\(url) is not text", fix: "check \(ReleasePlace.variable), or try again later")
        }
        return text
    }
}

/// The real one. Over HTTPS through `URLSessionTransport` (redirects followed to HTTPS only, the proxy of HTTPS_PROXY; on
/// Windows WinHTTP); nothing about the user or the machine is sent: a GET with `User-Agent: xless`, no cookie.
struct ReleaseFetcher: ReleaseFetching {
    var transport: any HTTPTransport = URLSessionTransport()
    /// Seconds without an answer before a request is given up.
    var timeout: TimeInterval = 60

    func download(_ url: String, to file: URL, limit: Int) async throws {
        if url.hasPrefix("file://") {
            let source = Self.localPath(url)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw XlessError(.upgrade, "there is no \(url)", fix: "is there such a release? `xless upgrade --check` says which is the latest")
            }
            try FileManager.default.copyItem(at: source, to: file)
            return
        }
        guard url.hasPrefix("https://"), let address = URL(string: url) else {
            throw XlessError(.upgrade, "\(url) is not https", fix: "unset \(ReleasePlace.variable), or point it at a release base over https")
        }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("xless", forHTTPHeaderField: "User-Agent")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw XlessError(.upgrade, "cannot write \(file.path)", fix: "check the disk's free space and the directory's permissions")
        }
        let handle = try FileHandle(forWritingTo: file)
        let written = Counter()
        let response: HTTPURLResponse
        do {
            (response, _) = try await transport.stream(request) { chunk in
                guard written.add(chunk.count) <= limit else { throw XlessError(.upgrade, "\(url) is larger than any file of a release", fix: "check \(ReleasePlace.variable)") }
                try handle.write(contentsOf: chunk)
            }
            try handle.close()
        } catch let error as XlessError {
            try? handle.close()
            throw error
        } catch {
            try? handle.close()
            throw XlessError(.upgrade, "cannot get \(url): \(error.localizedDescription)",
                             fix: "check the connection (and HTTPS_PROXY), and try again; nothing was changed")
        }
        switch response.statusCode {
        case 200..<300: return
        case 404: throw XlessError(.upgrade, "there is no \(url) (404)", fix: "is there such a release, with a package for this system? `xless upgrade --check` says which is the latest")
        default: throw XlessError(.upgrade, "\(address.host ?? url) answered \(response.statusCode) for \(url)", fix: "try again later; nothing was changed")
        }
    }

    /// The path of a `file://` address, as the installers take it: the rest of it as it is (spaces and all), else decoded.
    static func localPath(_ url: String) -> URL {
        var path = String(url.dropFirst("file://".count))
        if !FileManager.default.fileExists(atPath: path), let decoded = path.removingPercentEncoding { path = decoded }
        #if os(Windows)
        if path.wholeMatch(of: /\/[A-Za-z]:[\\\/].*/) != nil { path.removeFirst() }
        #endif
        return URL(fileURLWithPath: path)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add(_ n: Int) -> Int { lock.withLock { count += n; return count } }
    }
}

/// One release's files, each checked against its SHA256SUMS before it is used.
struct ReleaseDownload: Sendable {
    /// The largest file of a release that is taken (as install.ps1's limit).
    static let largest = 512 << 20

    let place: ReleasePlace
    let target: ReleaseTarget
    var fetcher: any ReleaseFetching = ReleaseFetcher()

    /// The latest release's version, from the name of this system's package in its SHA256SUMS.
    func latest() async throws -> String {
        let sums = ReleaseSums.parse(try await fetcher.text(place.latestSums))
        guard let version = ReleaseSums.version(in: sums, for: target) else {
            throw XlessError(.upgrade, "the latest release at \(place.base) has no package for \(target.os) \(target.arch)",
                             fix: "try again later; the releases are at \(place.base)")
        }
        return version
    }

    /// `version`'s SHA256SUMS: its text, and name → sum.
    func sums(of version: String) async throws -> (text: String, sums: [String: String]) {
        let text = try await fetcher.text(place.file("SHA256SUMS", of: version))
        return (text, ReleaseSums.parse(text))
    }

    /// `name` of `version` into `directory`, checked against `sums`. Nothing else is done with a file that is not the one listed.
    func fetch(_ name: String, of version: String, sums: [String: String], into directory: URL) async throws -> URL {
        guard let want = sums[name] else {
            throw XlessError(.upgrade, "the SHA256SUMS of xless \(version) does not list \(name)", fix: "nothing was changed; the releases are at \(place.base)")
        }
        let file = directory.appendingPathComponent(name)
        try await fetcher.download(place.file(name, of: version), to: file, limit: Self.largest)
        let got = try Self.sha256(of: file)
        guard got == want else {
            try? FileManager.default.removeItem(at: file)
            throw XlessError(.upgrade, "sha256 mismatch for \(name) (got \(got), want \(want))",
                             fix: "nothing was changed; try again, and report it if it stays (https://github.com/fmsouza/xless/issues)")
        }
        return file
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The lines that install xless without xless.
enum InstallLine {
    static func posix(version: String? = nil, prefix: String? = nil) -> String {
        let assignments = [version.map { "XLESS_VERSION=\($0)" }, prefix.map { "XLESS_PREFIX=\(ShellWord.quoted($0))" }].compactMap { $0 }
        return "curl -fsSL \(ReleasePlace.github)/latest/download/install.sh | \((assignments + ["sh"]).joined(separator: " "))"
    }

    static func windows(version: String? = nil) -> String {
        (version.map { "$env:XLESS_VERSION = '\($0)'; " } ?? "") + "irm \(ReleasePlace.github)/latest/download/install.ps1 | iex"
    }
}
