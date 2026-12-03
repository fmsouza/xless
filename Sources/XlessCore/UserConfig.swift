import Foundation
import Yams

/// Where the secrets live: `secrets: { backend: vault }` (the encrypted store, the default),
/// `secrets: { backend: helper, helper: <name> }` (the external credential helper `xless-credential-<name>` on PATH),
/// `secrets: { backend: keychain }` (the macOS Keychain: the login keychain, or the keychain file `keychain: <path>`
/// names), `secrets: { backend: windows }` (Windows: xless's file, its key sealed by DPAPI in Credential Manager) or
/// `secrets: { backend: secret-service }` (Linux: the Secret Service on the session bus, GNOME Keyring or KWallet; the
/// collection of the alias `default`, or the one `collection: <alias or label>` names).
public enum SecretsBackend: Sendable, Equatable {
    case vault
    case helper(String)
    /// The macOS Keychain; the path of a keychain file, nil for the login keychain.
    case keychain(String?)
    /// Windows' DPAPI, with the key in Credential Manager.
    case windows
    /// The Secret Service: the collection (an alias or a label; nil for the alias `default`), and whether a session in
    /// clear on the bus is accepted where the encrypted one is not offered (`allow-plain: true`).
    case secretService(collection: String?, allowPlain: Bool)

    /// Lower-case letters, digits and `. _ -`, starting with a letter or digit, at most 64 characters: a name, never a
    /// path (`pass`, `secret-tool`).
    public static func isValidHelperName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,63}/) != nil
    }

    static let example = "secrets: { backend: helper, helper: pass } (or backend: keychain on a Mac, backend: windows on Windows, backend: secret-service on Linux, or backend: vault, the default)"

    /// The `secrets` value of config.yml (nil: not set).
    static func parse(_ value: Any?, file: String) throws -> SecretsBackend {
        guard let value else { return .vault }
        func bad(_ why: String) -> XlessError {
            XlessError(.config, "\(file): \(why)", fix: "write it as \(example)")
        }
        guard let map = value as? [String: Any] else { throw bad("`secrets` is not a mapping") }
        if let extra = map.keys.sorted().first(where: { !["backend", "helper", "keychain", "collection", "allow-plain"].contains($0) }) {
            throw bad("`secrets` has an unknown key `\(extra)`")
        }
        let backend = map["backend"].map { "\($0)" } ?? "vault"
        if backend != "helper", map["helper"] != nil { throw bad("`secrets.helper` is only for `backend: helper`") }
        if backend != "keychain", map["keychain"] != nil { throw bad("`secrets.keychain` is only for `backend: keychain`") }
        for key in ["collection", "allow-plain"] where backend != "secret-service" && map[key] != nil {
            throw bad("`secrets.\(key)` is only for `backend: secret-service`")
        }
        switch backend {
        case "vault":
            return .vault
        case "windows":
            return .windows
        case "secret-service":
            var collection: String?
            if let value = map["collection"] {
                guard let name = value as? String, !name.isEmpty, name.count <= 255, !name.contains("\0") else {
                    throw bad("`secrets.collection` is the alias or the label of a collection of the Secret Service (login, or a keyring's name); leave it out for the default one")
                }
                collection = name
            }
            var allowPlain = false
            if let value = map["allow-plain"] {
                guard let flag = value as? Bool else { throw bad("`secrets.allow-plain` is true or false") }
                allowPlain = flag
            }
            return .secretService(collection: collection, allowPlain: allowPlain)
        case "keychain":
            guard let value = map["keychain"] else { return .keychain(nil) }
            guard let path = value as? String, path.hasPrefix("/"), !path.contains("\0") else {
                throw bad("`secrets.keychain` is the absolute path of a keychain file (/Users/<you>/Library/Keychains/<name>.keychain-db); leave it out for the login keychain")
            }
            return .keychain(path)
        case "helper":
            guard let name = map["helper"] as? String else { throw bad("`backend: helper` needs `helper: <name>`") }
            guard isValidHelperName(name) else {
                throw bad("`secrets.helper` \(name) is not a helper name (lower-case letters, digits, . _ -; xless runs xless-credential-<name> from PATH)")
            }
            return .helper(name)
        default:
            throw bad("`secrets.backend` \(backend) is none of vault, helper, keychain, windows and secret-service")
        }
    }
}

/// The user's own xless settings, `$XDG_CONFIG_HOME/xless/config.yml` (else `~/.config/xless/config.yml`): plain
/// preferences, never a secret: `team`, the default Apple team (`xless team use`), `secrets`, where the secrets live
/// (`SecretsBackend`), and `unlock`, how long they may be held unlocked (`UnlockSettings`). Keys xless does not know are kept as they are when it writes the file (comments are not).
public struct UserConfig: Sendable, Equatable {
    public var team: String?

    public init(team: String? = nil) { self.team = team }

    public static func file(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if os(Windows)
        return UserPaths.directory(xdg: "XDG_CONFIG_HOME", env: env).appendingPathComponent("config.yml")
        #else
        if let xdg = env["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg).appendingPathComponent("xless/config.yml")
        }
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home).appendingPathComponent(".config/xless/config.yml")
        #endif
    }

    /// The settings; empty when the file does not exist.
    public static func load(env: [String: String] = ProcessInfo.processInfo.environment) throws -> UserConfig {
        let raw = try read(file(env: env))
        return UserConfig(team: (raw["team"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Where the secrets live (`secrets:`); the vault when the file or the key is absent. A malformed value is an error,
    /// never a silent fallback to another backend.
    public static func secretsBackend(env: [String: String] = ProcessInfo.processInfo.environment) throws -> SecretsBackend {
        let url = file(env: env)
        return try SecretsBackend.parse(try read(url)["secrets"], file: url.path)
    }

    /// Whether xless may look once a day for a newer release (`update: { check: daily }`, the default) or never
    /// (`update: { check: never }`). A malformed value is an error.
    public static func checksForUpdates(env: [String: String] = ProcessInfo.processInfo.environment) throws -> Bool {
        let url = file(env: env)
        guard let value = try read(url)["update"] else { return true }
        let bad = XlessError(.config, "\(url.path): `update` is not `{ check: daily }` or `{ check: never }`", fix: "write it as update: { check: never }, or remove it")
        guard let map = value as? [String: Any], map.keys.allSatisfy({ $0 == "check" }) else { throw bad }
        switch map["check"].map({ "\($0)" }) ?? "daily" {
        case "daily": return true
        case "never": return false
        default: throw bad
        }
    }

    /// Changes the settings and writes the file (atomically, mode 0644), keeping the keys `UserConfig` does not know.
    public static func update(env: [String: String] = ProcessInfo.processInfo.environment, _ change: (inout UserConfig) -> Void) throws {
        let url = file(env: env)
        var raw = try read(url)
        var config = UserConfig(team: raw["team"] as? String)
        change(&config)
        if let team = config.team { raw["team"] = team } else { raw.removeValue(forKey: "team") }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = raw.isEmpty ? "" : try Yams.dump(object: raw, sortKeys: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            #if !os(Windows)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            #endif
        } catch {
            throw XlessError(.config, "cannot write \(url.path): \(error.localizedDescription)", fix: "check that the directory is writable")
        }
    }

    static func read(_ url: URL) throws -> [String: Any] {
        #if os(Windows)
        // Local application data on a share: its path as a URL would be another one, on the current drive.
        guard UserPaths.isOnDrive(url.path) else { throw XlessError(.config, "\(url.path) is not on a drive", fix: "set XDG_CONFIG_HOME to a directory on one") }
        #endif
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XlessError(.config, "cannot read \(url.path)", fix: "check its permissions, or remove it")
        }
        let object: Any?
        do { object = try Yams.load(yaml: text) } catch {
            throw XlessError(.config, "\(url.path) is not valid YAML", fix: "fix it, or remove it (it only holds preferences such as the default team)")
        }
        guard let object else { return [:] }
        guard let map = object as? [String: Any] else {
            throw XlessError(.config, "\(url.path) is not a YAML mapping", fix: "fix it, or remove it (e.g. `team: ABCDE12345`)")
        }
        return map
    }
}
