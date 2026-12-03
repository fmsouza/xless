import Foundation
import XlessCore
#if os(Windows)
import CXlessWindows
#endif

/// The line after a command that says a newer release is out: "xless x.y.z is out (you have a.b.c): xless upgrade", on
/// stderr, at most once a day. Only in a terminal (standard input and error), never in CI, with `--no-input`, inside what
/// xless runs (XLESS_NO_SECRET_STORE), in a build from source, with XLESS_NO_UPDATE_CHECK=1 or `update: { check: never }`
/// in config.yml. The lookup is a plain GET of the release base's latest SHA256SUMS (as the install line's), at most once a
/// day (its time is written before it is made, so offline too), in the background: a command never waits for it, and
/// nothing of it fails a command. Its result is kept in `$XDG_CACHE_HOME/xless/update-check.json` (`~/.cache/xless`; on
/// Windows xless's folder in LocalAppData) and told by this command when the lookup ended in time, else by the next one.
final class UpdateNotice: @unchecked Sendable {
    static let variable = "XLESS_NO_UPDATE_CHECK"
    static let day: TimeInterval = 86400

    struct Record: Codable, Equatable {
        /// When the latest release was last looked up (or tried).
        var checked: Date?
        var latest: String?
        /// When the notice was last given.
        var told: Date?
    }

    /// Whether the notice may be given here.
    static func isOn(env: [String: String], arguments: [String], noInput: Bool, current: String, interactive: Bool,
                     configAllows: () throws -> Bool) -> Bool {
        func on(_ name: String) -> Bool { !["", "0", "false"].contains((env.variable(name) ?? "").lowercased()) }
        guard ReleaseVersion.parse(current) != nil, interactive, !noInput else { return false }
        for name in [variable, InputGate.variable, "XLESS_NO_SECRET_STORE", "CI", "TF_BUILD", "JENKINS_URL", "BUILDKITE", "GITHUB_ACTIONS", "GITLAB_CI"] where on(name) {
            return false
        }
        // `upgrade` says it itself; `__agent` is no command of the user's.
        if let command = arguments.dropFirst().first, ["upgrade", "__agent"].contains(command) { return false }
        return (try? configAllows()) ?? false
    }

    /// Standard input and standard error are a terminal.
    static var isInteractive: Bool {
        #if os(Windows)
        return xless_std_is_console() != 0
        #else
        return isatty(0) == 1 && isatty(2) == 1
        #endif
    }

    static func file(env: [String: String]) -> URL? {
        #if os(Windows)
        return UserPaths.directory(xdg: "XDG_CACHE_HOME", env: env).appendingPathComponent("update-check.json")
        #else
        if let xdg = env["XDG_CACHE_HOME"], xdg.hasPrefix("/") { return URL(fileURLWithPath: xdg).appendingPathComponent("xless/update-check.json") }
        guard let home = env["HOME"], home.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: home).appendingPathComponent(".cache/xless/update-check.json")
        #endif
    }

    /// The notice of this process, started at its beginning; nil when it is off.
    static func begin(arguments: [String], noInput: Bool) -> UpdateNotice? {
        let env = ProcessInfo.processInfo.environment
        guard isOn(env: env, arguments: arguments, noInput: noInput, current: XlessVersion.current, interactive: isInteractive,
                   configAllows: { try UserConfig.checksForUpdates(env: env) }),
              let file = file(env: env), let place = try? ReleasePlace(env: env) else { return nil }
        let download = ReleaseDownload(place: place, target: .here, fetcher: ReleaseFetcher(timeout: 10))
        return UpdateNotice(file: file, current: XlessVersion.current) { try await download.latest() }
    }

    private let file: URL
    private let current: String
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var record: Record
    private var lookup: Task<Void, Never>?

    init(file: URL, current: String, clock: @escaping @Sendable () -> Date = { Date() }, latest: @escaping @Sendable () async throws -> String) {
        self.file = file
        self.current = current
        self.clock = clock
        record = (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: file))) ?? Record()
        let now = clock()
        guard Self.isOld(record.checked, now: now) else { return }
        record.checked = now
        save()
        lookup = Task.detached { [self] in
            guard let version = try? await latest(), ReleaseVersion.parse(version) != nil else { return }
            lock.withLock { record.latest = version }
            save()
        }
    }

    /// After the command: the line, when a newer release is known and it was not given in the last day. Never waits.
    func end(write: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) {
        let now = clock()
        let latest: String? = lock.withLock {
            guard let latest = record.latest, Upgrade.isNewer(latest, than: current), Self.isOld(record.told, now: now) else { return nil }
            record.told = now
            return latest
        }
        guard let latest else { return }
        save()
        write("xless \(latest) is out (you have \(current)): xless upgrade")
    }

    /// Waits for the lookup (tests).
    func settle() async { await lookup?.value }

    var stored: Record { lock.withLock { record } }

    private static func isOld(_ date: Date?, now: Date) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) >= day || date > now
    }

    private func save() {
        let data: Data? = lock.withLock { try? JSONEncoder().encode(record) }
        guard let data else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
