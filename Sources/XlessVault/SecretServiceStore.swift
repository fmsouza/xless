import Foundation
import XlessCore

/// The Secret Service (`org.freedesktop.secrets` on the session bus: GNOME Keyring, KWallet 5.97 and later, KeePassXC)
/// as a `NativeCredentialStore` (`secrets: { backend: secret-service }`). xless speaks D-Bus itself (no libsecret, no
/// helper, no `secret-tool`), so a value is never on a command line, in the environment or in a file.
///
/// One item per entry, in the collection of the alias `default` (or the one `secrets.collection` names, by alias or by
/// label), made exactly as the `secret-tool` credential helper makes it: attributes `application=xless` and
/// `xless-name=<NAME>`, label `xless <NAME> <kind and IDs as JSON>`. Each reads what the other wrote. The secrets travel
/// encrypted (`SecretServiceDH`), in clear only where config.yml allows it (`allow-plain: true`).
///
/// A locked collection is unlocked by the keyring, in its own window; with `--no-input`, or no display, that window is
/// not asked for and the command stops (exit 23). No bus, no service, no answer: an error that names the vault, never
/// another store.
final class SecretServiceStore: NativeCredentialStore, @unchecked Sendable {
    static let busName = "org.freedesktop.secrets"
    static let root = "/org/freedesktop/secrets"
    static let serviceInterface = "org.freedesktop.Secret.Service"
    static let collectionInterface = "org.freedesktop.Secret.Collection"
    static let itemInterface = "org.freedesktop.Secret.Item"
    static let promptInterface = "org.freedesktop.Secret.Prompt"
    static let properties = "org.freedesktop.DBus.Properties"

    let backend = "secret-service"
    let place: String
    /// `secrets.collection`: an alias or a label; nil for the alias `default`.
    let collection: String?
    let allowPlain: Bool
    private let env: [String: String]
    private let connect: @Sendable () throws -> any DBusLink
    private let callTimeout: TimeInterval
    private let promptTimeout: TimeInterval

    private struct Connection {
        let client: DBusClient
        let session: String
        let cipher: SecretServiceCipher
        let collection: String
    }

    private let lock = NSLock()
    private var connection: Connection?

    /// - Parameters:
    ///   - connect: the session bus (`UnixDBusLink.session`).
    ///   - callTimeout: how long a call may take, in seconds; promptTimeout: how long the keyring's window may stay open.
    init(collection: String?, allowPlain: Bool, env: [String: String], connect: @escaping @Sendable () throws -> any DBusLink,
         callTimeout: TimeInterval = 25, promptTimeout: TimeInterval = 120) {
        self.collection = collection
        self.allowPlain = allowPlain
        self.env = env
        self.connect = connect
        self.callTimeout = callTimeout
        self.promptTimeout = promptTimeout
        place = collection.map { "the Secret Service's collection \($0)" } ?? "the Secret Service's default collection"
    }

    var unlocking: String { "your keyring unlocks it with your login, or asks for its password in a window of its own" }

    var passwordChange: String {
        "a keyring's password is the keyring's own: change it in Seahorse (Passwords and Keys) or KWallet Manager (the login keyring's is usually your login password)"
    }

    func howToRemove(_ name: String) -> String {
        "remove it in Seahorse (Passwords and Keys) or KWallet Manager (the item xless \(name) …), or with `secret-tool clear application xless xless-name \(name)`"
    }

    private static func attributes(_ name: String) -> [String: String] { ["application": "xless", "xless-name": name] }

    // MARK: NativeCredentialStore

    func items() throws -> [NativeItem] {
        try using("list xless's items") { c in
            try search(c, ["application": "xless"]).compactMap { path in
                let all: [String: DBusValue]
                do {
                    all = try c.client.call(Self.busName, path, Self.properties, "GetAll", [.string(Self.itemInterface)]).first?.dictionary ?? [:]
                } catch let e as DBusError where Self.isGone(e) { return nil } // removed since the search
                guard let attributes = all["Attributes"]?.variant?.stringDictionary, let name = attributes["xless-name"] else { return nil }
                let label = all["Label"]?.variant?.string ?? "", prefix = "xless \(name) "
                return NativeItem(name: name, description: label.hasPrefix(prefix) ? String(label.dropFirst(prefix.count)) : "")
            }
        }
    }

    func value(of name: String) throws -> SecretBytes? {
        try using("read \(name)") { c in
            guard let path = try search(c, Self.attributes(name)).first else { return nil }
            let reply: [DBusValue]
            do {
                reply = try c.client.call(Self.busName, path, Self.itemInterface, "GetSecret", [.objectPath(c.session)])
            } catch let e as DBusError where e.kind == .remote("org.freedesktop.Secret.Error.IsLocked") {
                try unlock(c.client, [path], doing: "read \(name)")
                reply = try c.client.call(Self.busName, path, Self.itemInterface, "GetSecret", [.objectPath(c.session)])
            }
            guard case .structure(let fields) = reply.first, fields.count == 4, let parameters = fields[1].bytes, var value = fields[2].bytes else {
                throw DBusError.malformed("the secret of \(name)")
            }
            defer { value.withUnsafeMutableBytes { SecretBytes.zero($0) } }
            return try c.cipher.open(parameters: parameters, value: value)
        }
    }

    func write(_ name: String, description: String, value: SecretBytes) throws {
        try using("store \(name)") { c in
            let sealed = try c.cipher.seal(value)
            var bytes = sealed.value
            defer { bytes.withUnsafeMutableBytes { SecretBytes.zero($0) } }
            let text = value.withUnsafeBytes { String(validating: $0, as: UTF8.self) != nil }
            let properties = DBusValue.propertyDictionary([
                "org.freedesktop.Secret.Item.Label": .string("xless \(name) \(description)"),
                "org.freedesktop.Secret.Item.Attributes": .stringDictionary(Self.attributes(name)),
            ])
            let secret = DBusValue.structure([.objectPath(c.session), .bytes(sealed.parameters), .bytes(bytes), .string(text ? "text/plain" : "application/octet-stream")])
            // replace: the item of the same attributes is changed in place (its label and value), as `secret-tool store` does.
            let reply = try c.client.call(Self.busName, c.collection, Self.collectionInterface, "CreateItem", [properties, secret, .boolean(true)])
            guard reply.count == 2, let prompt = reply[1].objectPath else { throw DBusError.malformed("CreateItem's reply") }
            if prompt != "/" { try runPrompt(c.client, prompt, doing: "store \(name)") }
        }
    }

    func remove(_ name: String) throws {
        try using("remove \(name)") { c in
            for path in try search(c, Self.attributes(name)) {
                let reply: [DBusValue]
                do { reply = try c.client.call(Self.busName, path, Self.itemInterface, "Delete") } catch let e as DBusError where Self.isGone(e) { continue }
                if let prompt = reply.first?.objectPath, prompt != "/" { try runPrompt(c.client, prompt, doing: "remove \(name)") }
            }
        }
    }

    // MARK: The session

    /// `body` with the connection (opened, and the collection unlocked, the first time), the lock held; a D-Bus failure
    /// as a `VaultError` that names the fix. A connection that broke is dropped, so the next call opens another.
    private func using<T>(_ doing: String, _ body: (Connection) throws -> T) throws -> T {
        try lock.withLock {
            do {
                let current = try connection ?? open()
                connection = current
                return try body(current)
            } catch let e as DBusError {
                if case .remote = e.kind {} else { connection = nil }
                throw failure(e, doing: doing)
            }
        }
    }

    private func open() throws -> Connection {
        let client = DBusClient(link: try connect(), timeout: callTimeout)
        try client.hello()
        let (session, cipher) = try openSession(client)
        let path = try findCollection(client)
        if try property(client, path, Self.collectionInterface, "Locked")?.boolean == true {
            try unlock(client, [path], doing: "unlock it")
        }
        return Connection(client: client, session: session, cipher: cipher, collection: path)
    }

    private func openSession(_ client: DBusClient) throws -> (String, SecretServiceCipher) {
        let dh = SecretServiceDH()
        do {
            let reply = try client.call(Self.busName, Self.root, Self.serviceInterface, "OpenSession", [.string(SecretServiceDH.algorithm), .variant(.bytes(dh.publicKey))])
            guard reply.count == 2, let peer = reply[0].variant?.bytes, let session = reply[1].objectPath else { throw DBusError.malformed("OpenSession's reply") }
            return (session, .aes(try dh.sharedKey(peer: peer)))
        } catch let e as DBusError where e.kind == .remote("org.freedesktop.DBus.Error.NotSupported") {
            guard allowPlain else {
                throw VaultError(.nativeStore, "the Secret Service does not offer the encrypted session (\(SecretServiceDH.algorithm)), only secrets in clear on the session bus",
                                 fix: "set `allow-plain: true` under `secrets:` in \(UserConfig.file(env: env).path) to accept that, \(vault)")
            }
            let reply = try client.call(Self.busName, Self.root, Self.serviceInterface, "OpenSession", [.string("plain"), .variant(.string(""))])
            guard reply.count == 2, let session = reply[1].objectPath else { throw DBusError.malformed("OpenSession's reply") }
            return (session, .plain)
        }
    }

    /// The collection's object path: by alias (`default`, or `secrets.collection`), else by label.
    private func findCollection(_ client: DBusClient) throws -> String {
        let alias = collection ?? "default"
        let found = try client.call(Self.busName, Self.root, Self.serviceInterface, "ReadAlias", [.string(alias)]).first?.objectPath ?? "/"
        if found != "/" { return found }
        guard let wanted = collection else {
            throw VaultError(.nativeStore, "the Secret Service has no default collection (no keyring is the default one)",
                             fix: "make a keyring the default in Seahorse (Passwords and Keys) or KWallet Manager, or name one in `secrets.collection`; \(vault)")
        }
        for path in try property(client, Self.root, Self.serviceInterface, "Collections")?.array?.compactMap(\.objectPath) ?? [] {
            if try property(client, path, Self.collectionInterface, "Label")?.string == wanted { return path }
        }
        throw VaultError(.nativeStore, "the Secret Service has no collection \(wanted) (neither an alias nor a label)",
                         fix: "name one that is there in `secrets.collection` (Seahorse and KWallet Manager list them), or leave it out for the default one")
    }

    private func property(_ client: DBusClient, _ path: String, _ interface: String, _ name: String) throws -> DBusValue? {
        try client.call(Self.busName, path, Self.properties, "Get", [.string(interface), .string(name)]).first?.variant
    }

    private func search(_ c: Connection, _ attributes: [String: String]) throws -> [String] {
        try c.client.call(Self.busName, c.collection, Self.collectionInterface, "SearchItems", [.stringDictionary(attributes)]).first?.array?.compactMap(\.objectPath) ?? []
    }

    /// Unlocks `paths`; the keyring may ask in its window (`runPrompt`).
    private func unlock(_ client: DBusClient, _ paths: [String], doing: String) throws {
        let reply = try client.call(Self.busName, Self.root, Self.serviceInterface, "Unlock", [.array("o", paths.map(DBusValue.objectPath))])
        guard reply.count == 2, let prompt = reply[1].objectPath else { throw DBusError.malformed("Unlock's reply") }
        if prompt != "/" { try runPrompt(client, prompt, doing: doing) }
    }

    /// Has the keyring show its window (`Prompt`) and waits for its answer (`Completed`). Not with `--no-input`, nor
    /// without a display, where nobody could answer it: then an `.inputNeeded` error (exit 23).
    private func runPrompt(_ client: DBusClient, _ prompt: String, doing: String) throws {
        let first = "unlock it first (log in to your desktop, or unlock it in Seahorse or KWallet Manager) and run again"
        if InputGate.isOff { throw VaultError.inputNeeded("the keyring's window to unlock \(place) (to \(doing))", fix: "\(first); \(vault)") }
        guard [env["DISPLAY"], env["WAYLAND_DISPLAY"]].contains(where: { !($0 ?? "").isEmpty }) else {
            throw VaultError(.inputNeeded, "\(place) is locked, and there is no display (DISPLAY, WAYLAND_DISPLAY) for the keyring's window to unlock it (to \(doing))",
                             fix: "\(first); \(vault)")
        }
        try client.addMatch("type='signal',interface='\(Self.promptInterface)',member='Completed',path='\(prompt)'")
        _ = try client.call(Self.busName, prompt, Self.promptInterface, "Prompt", [.string("")])
        let completed: [DBusValue]
        do {
            completed = try client.waitForSignal(path: prompt, interface: Self.promptInterface, member: "Completed", timeout: promptTimeout)
        } catch let e as DBusError where e.kind == .timeout {
            _ = try? client.call(Self.busName, prompt, Self.promptInterface, "Dismiss")
            throw VaultError(.nativeStore, "nobody answered the keyring's window to unlock \(place) within \(Int(promptTimeout)) s (to \(doing))", fix: "run again and answer it, or \(first)")
        }
        guard completed.first?.boolean == false else {
            throw VaultError(.nativeStore, "the keyring's window to unlock \(place) was dismissed (to \(doing))",
                             fix: "run again and unlock it there (with the keyring's password, usually your login password); \(vault)")
        }
    }

    // MARK: Errors

    private var vault: String { "or keep the secrets in xless's own encrypted store (`secrets: { backend: vault }` in \(UserConfig.file(env: env).path))" }

    private static func isGone(_ e: DBusError) -> Bool {
        ["org.freedesktop.Secret.Error.NoSuchObject", "org.freedesktop.DBus.Error.UnknownObject", "org.freedesktop.DBus.Error.UnknownMethod"].contains { e.kind == .remote($0) }
    }

    /// What went wrong, and what to do: never a silent fallback to another store.
    private func failure(_ e: DBusError, doing: String) -> VaultError {
        switch e.kind {
        case .noBus:
            return VaultError(.nativeStore, "there is no session bus to reach the Secret Service (\(e.message)), as over ssh without a desktop session, in a container or in WSL",
                              fix: "run xless in your desktop session, \(vault)")
        case .connection, .closed:
            return VaultError(.nativeStore, "cannot reach the Secret Service to \(doing): \(e.message)", fix: "check the session bus (DBUS_SESSION_BUS_ADDRESS), \(vault)")
        case .timeout:
            return VaultError(.nativeStore, "the Secret Service did not answer in time to \(doing) (\(e.message))",
                              fix: "check that your keyring (gnome-keyring-daemon, kwalletd, KeePassXC) is running and answers, \(vault)")
        case .remote("org.freedesktop.DBus.Error.ServiceUnknown"), .remote("org.freedesktop.DBus.Error.NameHasNoOwner"):
            return VaultError(.nativeStore, "nothing on the session bus provides the Secret Service (\(Self.busName)): no GNOME Keyring, KWallet 5.97 or later, or KeePassXC with its Secret Service integration is running",
                              fix: "start your keyring (or log in to a desktop that runs one), use `secrets: { backend: helper, helper: secret-tool }` with a keyring libsecret reaches, \(vault)")
        case .remote("org.freedesktop.Secret.Error.IsLocked"):
            return VaultError(.nativeStore, "\(place) is locked, and the Secret Service refused to \(doing)", fix: "unlock it in Seahorse or KWallet Manager and run again, \(vault)")
        case .remote, .malformed:
            return VaultError(.nativeStore, "\(place) failed to \(doing): \(e.description)", fix: "check the keyring (Seahorse, KWallet Manager), \(vault)")
        }
    }
}
