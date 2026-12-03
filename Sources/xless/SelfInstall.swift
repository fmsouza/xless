import Foundation
import XlessCore

/// The install of a release that this xless runs from, which `xless upgrade` replaces: never another one. Found from the
/// program's own path, and refused, with what to do instead, where an upgrade could not be made safely.
struct SelfInstall: Equatable {
    /// `<prefix>` of `<prefix>/bin/xless` and `<prefix>/share/xless` (scripts/install.sh); on Windows
    /// `%LOCALAPPDATA%\Programs\xless`, of `bin\xless.exe` and `share\xless` (scripts/install.ps1).
    let prefix: URL

    /// What is asked of the system.
    struct Facts {
        /// The program, its links resolved.
        var executable: URL
        /// The version this xless is (`XlessVersion.current`).
        var version: String
        var windows: Bool
        /// Windows: `%LOCALAPPDATA%\Programs`, where install.ps1 installs.
        var programs: URL?
        /// Linux and macOS: the effective user's number.
        var user: UInt32?
        /// Windows: the terminal is elevated, and XLESS_ALLOW_ELEVATED=1 is not set.
        var elevated = false
        var isWritable: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) }
        /// Its owner's number; nil when it cannot be told.
        var owner: (URL) -> UInt32? = { url in
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.ownerAccountID] as? NSNumber)?.uint32Value
        }
    }

    static func locate(_ facts: Facts) throws -> SelfInstall {
        let exe = facts.executable
        let line = facts.windows ? InstallLine.windows() : InstallLine.posix()
        if facts.version == XlessVersion.development {
            throw XlessError(.upgrade, "this xless is a build from source (\(facts.version)), not a release",
                             fix: "update the checkout and build it again (swift build, or scripts/install-native.sh); `xless upgrade` replaces an install of a release")
        }
        if let manager = packageManager(of: exe) {
            throw XlessError(.upgrade, "this xless was installed by \(manager.name) (\(exe.path))", fix: "upgrade it with \(manager.name): \(manager.command)")
        }
        let bin = exe.deletingLastPathComponent()
        let prefix = bin.deletingLastPathComponent()
        let share = prefix.appendingPathComponent("share").appendingPathComponent("xless")
        guard exe.lastPathComponent == (facts.windows ? "xless.exe" : "xless"), bin.lastPathComponent == "bin",
              FileManager.default.fileExists(atPath: share.appendingPathComponent("VERSION").path) else {
            throw XlessError(.upgrade, "\(exe.path) is not installed as a release installs it (bin/xless beside share/xless/VERSION)",
                             fix: "install the release with the install line, which `xless upgrade` can then upgrade: \(line)")
        }
        // share/xless/VERSION, which every release has (scripts/package-release.sh).
        let found = (try? String(contentsOf: share.appendingPathComponent("VERSION"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "no release"
        guard found == facts.version else {
            throw XlessError(.upgrade, "this xless is \(facts.version), but its share directory \(share.path) is from xless \(found)",
                             fix: "install xless again, program and share together: \(facts.windows ? InstallLine.windows() : InstallLine.posix(prefix: prefix.path))")
        }
        if facts.windows {
            guard let programs = facts.programs, same(prefix, programs.appendingPathComponent("xless")) else {
                throw XlessError(.upgrade, "\(prefix.path) is not where install.ps1 installs xless (%LOCALAPPDATA%\\Programs\\xless)",
                                 fix: "install it with the install line, or replace it by hand: \(line)")
            }
            if facts.elevated {
                throw XlessError(.upgrade, "this terminal is elevated (\"as administrator\"), and what it installs may be another user's",
                                 fix: "run xless upgrade in a terminal that is not; where there is no other (a CI runner), set XLESS_ALLOW_ELEVATED=1")
            }
        } else if let user = facts.user, let owner = facts.owner(exe), owner != user {
            throw XlessError(.upgrade, "\(exe.path) belongs to user \(owner), and this runs as user \(user)",
                             fix: user == 0 ? "run xless upgrade as that user, without sudo (it needs none)" : "run xless upgrade as the user who installed it")
        }
        for dir in [bin, prefix.appendingPathComponent("share"), share] where !facts.isWritable(dir) {
            throw XlessError(.upgrade, "\(dir.path) is not writable by you, so xless cannot replace itself there",
                             fix: facts.windows ? "install it with the install line: \(line)"
                                 : "run xless upgrade as the user who installed it, or install xless in a directory of yours: \(InstallLine.posix(prefix: "$HOME/.local"))")
        }
        return SelfInstall(prefix: prefix)
    }

    /// A package manager's own install: it upgrades what it installed.
    static func packageManager(of executable: URL) -> (name: String, command: String)? {
        let parts = executable.pathComponents.map { $0.lowercased() }
        if parts.contains("cellar") { return ("Homebrew", "brew upgrade xless") }
        if let i = parts.firstIndex(of: "scoop"), parts.dropFirst(i).contains("apps") { return ("Scoop", "scoop update xless") }
        if let i = parts.firstIndex(of: "winget"), parts.dropFirst(i).contains("packages") { return ("winget", "winget upgrade xless") }
        return nil
    }

    private static func same(_ one: URL, _ other: URL) -> Bool {
        func key(_ url: URL) -> String {
            var path = url.standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/").lowercased()
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return key(one) == key(other)
    }
}
