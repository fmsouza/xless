import Foundation
import XlessCore
#if os(Windows)
import CXlessWindows
#endif

/// `xless upgrade`'s decisions, the same on every system; the install itself is `PosixUpgrade` (the release's own install.sh) or
/// `WindowsUpgrade` (install.ps1's steps, in xless: it starts no program on Windows).
struct Upgrade {
    var current: String
    var download: ReleaseDownload

    /// `--check`: what is installed and what the latest release is.
    struct Check: Codable, Equatable {
        let installed: String
        let latest: String
        /// The latest release is newer than this xless.
        let newer: Bool
        /// The latest release's page, with its notes.
        let notes: String
    }

    func check() async throws -> Check {
        let latest = try await download.latest()
        return Check(installed: current, latest: latest, newer: Self.isNewer(latest, than: current), notes: download.place.notes(latest))
    }

    static func isNewer(_ version: String, than current: String) -> Bool {
        guard let new = ReleaseVersion.parse(version) else { return false }
        guard let old = ReleaseVersion.parse(current) else { return false }
        return new > old
    }

    enum Choice: Equatable {
        /// Nothing to install: what is said instead.
        case nothing(String)
        case install(String, older: Bool)
    }

    /// What to install: `requested` (`--version`), else the latest; never an older release than this one unless it was named.
    func choose(requested: String?, latest: () async throws -> String) async throws -> Choice {
        let wanted: String
        if let requested {
            guard let version = ReleaseVersion.normalized(requested) else {
                throw XlessError(.upgrade, "--version \(requested) is no version", fix: "give a release's version, x.y.z (`xless upgrade --check` says the latest)")
            }
            wanted = version
        } else {
            wanted = try await latest()
        }
        if wanted == current { return .nothing("xless \(current) is installed already\(requested == nil ? ", the latest release" : "")") }
        let older = ReleaseVersion.parse(current).map { old in ReleaseVersion.parse(wanted).map { $0 < old } ?? false } ?? false
        if older, requested == nil {
            return .nothing("this xless (\(current)) is newer than the latest release (\(wanted)): nothing to upgrade")
        }
        return .install(wanted, older: older)
    }

    /// Said before a downgrade is confirmed.
    static func olderWarning(_ version: String, current: String) -> String {
        "xless \(version) is older than this one (\(current)). An older xless reads a secret store that a newer one changed, but "
            + "changes nothing in it, and may not read entries that a newer one wrote (docs/secrets.md#store-format-and-older-xless-releases)."
    }
}

/// Windows: scripts/install.ps1's steps, in xless, for `%LOCALAPPDATA%\Programs\xless`: the zip checked against SHA256SUMS
/// before anything is replaced, unpacked with the same checks, then the program's files swapped file by file (the running
/// xless.exe is renamed aside: Windows does not let it be deleted, nor overwritten), and put back on a failure. What could not be
/// deleted (the files of an xless that still runs) goes at the next start. The download is staged inside the install, so that it
/// has the install's permissions (only the user, the system and the administrators). Ctrl-C waits for the swap to end.
struct WindowsUpgrade {
    var download: ReleaseDownload
    /// Runs the swap with Ctrl-C held (Windows); as it is elsewhere (tests).
    var holdingInterrupts: (() throws -> Void) throws -> Void = WindowsUpgrade.holding

    func install(_ version: String, into install: SelfInstall, say: (String) -> Void) async throws {
        let fm = FileManager.default
        let root = install.prefix
        TreeSwap.removeLeftovers(in: root)
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let stage = root.appendingPathComponent("\(TreeSwap.reserved)new.\(id)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let (_, sums) = try await download.sums(of: version)
        let name = download.target.package(version)
        say("downloading \(name)")
        let zip = try await download.fetch(name, of: version, sums: sums, into: stage)
        say(Self.provenance)
        let unpacked = stage.appendingPathComponent("xless")
        try ReleaseZip.extract(zip, top: download.target.top(version), into: unpacked)
        let stamped = (try? String(contentsOf: unpacked.appendingPathComponent("share/xless/VERSION"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fm.fileExists(atPath: unpacked.appendingPathComponent("bin/xless.exe").path), stamped == version else {
            throw XlessError(.upgrade, "\(name) has no bin\\xless.exe, or no share\\xless\\VERSION of \(version)", fix: "nothing was changed; report it (https://github.com/fmsouza/xless/issues)")
        }
        let old = root.appendingPathComponent("\(TreeSwap.reserved)old.\(id)")
        try holdingInterrupts { try TreeSwap.replace(root, with: unpacked, keepingOldIn: old) }
        try? fm.removeItem(at: old) // the running xless.exe and its libraries stay until the next start
    }

    static func holding(_ body: () throws -> Void) throws {
        #if os(Windows)
        let held = xless_interrupt_begin() == 0
        defer { if held { xless_interrupt_end() } }
        #endif
        try body()
    }

    /// At every start on Windows: what the last upgrade could not delete while it ran.
    static func removeLeftovers(executable: URL) {
        let bin = executable.deletingLastPathComponent()
        let root = bin.deletingLastPathComponent()
        guard bin.lastPathComponent.lowercased() == "bin",
              FileManager.default.fileExists(atPath: root.appendingPathComponent("share/xless/VERSION").path) else { return }
        TreeSwap.removeLeftovers(in: root)
    }

    static let provenance = "the zip's provenance attestation was not checked: xless starts no program on Windows, and checking it needs gh "
        + "(`gh attestation verify <zip> -R fmsouza/xless`, docs/install.md#check-a-download); its checksum was"
}
