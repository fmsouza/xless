import Foundation
@testable import XlessCore
@testable import XlessVault

/// A Secret Service on a fake session bus, at the level of D-Bus messages, the way GNOME Keyring answers: collections
/// with aliases and labels, items with attributes, a label and a secret, sessions (plain or the DH one, whose secrets
/// travel encrypted), prompts that complete with a signal, and failures on demand (nothing owns the name, nothing
/// answers, no DH). What a test reads of it goes through its lock.
final class FakeSecretService: @unchecked Sendable {
    static let root = "/org/freedesktop/secrets"

    struct Item {
        var collection: String
        var label: String
        var attributes: [String: String]
        var secret: [UInt8]
        var contentType: String
    }

    private let lock = NSLock()
    private var collections: [String: (label: String, locked: Bool)] = [:]
    private var aliases: [String: String] = [:]
    private var items: [String: Item] = [:]
    private var sessions: [String: SecretServiceCipher] = [:]
    private var prompts: [String: () -> DBusValue] = [:]
    private var matches: [String] = []
    private var next = 0
    private var _calls: [String] = []
    private var _wire: [[UInt8]] = []

    /// Something owns org.freedesktop.secrets.
    var owned = true
    /// It never answers a call to the Secret Service (the bus itself still does).
    var hangs = false
    var supportsDH = true
    /// A prompt ends dismissed.
    var dismiss = false

    init(defaultLocked: Bool = false) {
        collections["\(Self.root)/collection/login"] = ("Login", defaultLocked)
        collections["\(Self.root)/collection/session"] = ("Session", false)
        aliases["default"] = "\(Self.root)/collection/login"
        aliases["session"] = "\(Self.root)/collection/session"
    }

    /// The members called, in order ("OpenSession", "Prompt", …).
    var calls: [String] { lock.withLock { _calls } }
    /// The values as they passed on the bus, both ways.
    var wire: [[UInt8]] { lock.withLock { _wire } }
    var allItems: [Item] { lock.withLock { items.keys.sorted().map { items[$0]! } } }

    func addCollection(label: String, locked: Bool = false) {
        lock.withLock { collections["\(Self.root)/collection/\(label.lowercased())"] = (label, locked) }
    }

    func removeAlias(_ name: String) { lock.withLock { aliases[name] = nil } }
    func setLocked(_ locked: Bool, alias: String = "default") { lock.withLock { collections[aliases[alias]!]!.locked = locked } }
    func isLocked(alias: String = "default") -> Bool { lock.withLock { collections[aliases[alias]!]!.locked } }

    /// An item as another program (the secret-tool helper) stores it, in the default collection.
    func addItem(label: String, attributes: [String: String], secret: String, alias: String = "default") {
        lock.withLock {
            next += 1
            items["\(aliases[alias]!)/\(next)"] = Item(collection: aliases[alias]!, label: label, attributes: attributes, secret: Array(secret.utf8), contentType: "text/plain")
        }
    }

    // MARK: The bus

    func handle(_ call: DBusMessage) -> [DBusMessage] {
        lock.withLock {
            _calls.append(call.member ?? "?")
            if call.destination == "org.freedesktop.DBus" {
                switch call.member {
                case "Hello": return [reply(call, [.string(":1.42")])]
                case "AddMatch":
                    matches.append(call.body.first?.string ?? "")
                    return [reply(call, [])]
                default: return [error(call, "org.freedesktop.DBus.Error.UnknownMethod", "no \(call.member ?? "")")]
                }
            }
            guard call.destination == "org.freedesktop.secrets" else { return [error(call, "org.freedesktop.DBus.Error.ServiceUnknown", "no such name")] }
            guard owned else {
                return [error(call, "org.freedesktop.DBus.Error.ServiceUnknown", "The name org.freedesktop.secrets was not provided by any .service files")]
            }
            if hangs { return [] }
            do { return try secrets(call) } catch let failure as Failure { return [error(call, failure.name, failure.text)] } catch {
                return [self.error(call, "org.freedesktop.DBus.Error.Failed", "\(error)")]
            }
        }
    }

    private struct Failure: Error {
        let name: String, text: String
        static func locked(_ path: String) -> Failure { Failure(name: "org.freedesktop.Secret.Error.IsLocked", text: "Cannot get secret of a locked object") }
        static let noObject = Failure(name: "org.freedesktop.Secret.Error.NoSuchObject", text: "The object does not exist")
        static let bad = Failure(name: "org.freedesktop.DBus.Error.InvalidArgs", text: "bad arguments")
    }

    private func secrets(_ call: DBusMessage) throws -> [DBusMessage] {
        let path = call.path ?? "", args = call.body
        switch (call.interface ?? "", call.member ?? "") {
        case ("org.freedesktop.Secret.Service", "OpenSession"):
            guard args.count == 2, let algorithm = args[0].string, let input = args[1].variant else { throw Failure.bad }
            next += 1
            let session = "\(Self.root)/session/s\(next)"
            switch algorithm {
            case "plain":
                sessions[session] = .plain
                return [reply(call, [.variant(.string("")), .objectPath(session)])]
            case SecretServiceDH.algorithm where supportsDH:
                guard let peer = input.bytes else { throw Failure.bad }
                let mine = SecretServiceDH()
                sessions[session] = .aes(try mine.sharedKey(peer: peer))
                return [reply(call, [.variant(.bytes(mine.publicKey)), .objectPath(session)])]
            default:
                throw Failure(name: "org.freedesktop.DBus.Error.NotSupported", text: "Algorithms other than 'plain' are not supported")
            }
        case ("org.freedesktop.Secret.Service", "ReadAlias"):
            return [reply(call, [.objectPath(aliases[args.first?.string ?? ""] ?? "/")])]
        case ("org.freedesktop.Secret.Service", "Unlock"):
            guard let paths = args.first?.array?.compactMap(\.objectPath) else { throw Failure.bad }
            let locked = paths.filter { collections[$0]?.locked == true }
            guard !locked.isEmpty else { return [reply(call, [.array("o", paths.map(DBusValue.objectPath)), .objectPath("/")])] }
            next += 1
            let prompt = "\(Self.root)/prompt/p\(next)"
            prompts[prompt] = { [unowned self] in
                for path in locked { collections[path]?.locked = false }
                return .array("o", paths.map(DBusValue.objectPath))
            }
            return [reply(call, [.array("o", []), .objectPath(prompt)])]
        case ("org.freedesktop.Secret.Prompt", "Prompt"):
            guard let action = prompts.removeValue(forKey: path) else { throw Failure.noObject }
            var answer = [reply(call, [])]
            let result = dismiss ? DBusValue.variant(.string("")) : .variant(action())
            if matches.contains(where: { $0.contains("path='\(path)'") && $0.contains("member='Completed'") }) {
                answer.append(DBusMessage(kind: .signal, serial: serial(), path: path, interface: "org.freedesktop.Secret.Prompt", member: "Completed",
                                          sender: ":1.1", body: [.boolean(dismiss), result]))
            }
            return answer
        case ("org.freedesktop.Secret.Prompt", "Dismiss"):
            prompts[path] = nil
            return [reply(call, [])]
        case ("org.freedesktop.DBus.Properties", "Get"):
            guard args.count == 2, let name = args[1].string else { throw Failure.bad }
            guard let value = try properties(of: path)[name] else { throw Failure(name: "org.freedesktop.DBus.Error.InvalidArgs", text: "No such property \(name)") }
            return [reply(call, [.variant(value)])]
        case ("org.freedesktop.DBus.Properties", "GetAll"):
            return [reply(call, [.propertyDictionary(try properties(of: path))])]
        case ("org.freedesktop.Secret.Collection", "SearchItems"):
            guard collections[path] != nil, let wanted = args.first?.stringDictionary else { throw Failure.noObject }
            let found = items.keys.sorted().filter { key in
                let item = items[key]!
                return item.collection == path && wanted.allSatisfy { item.attributes[$0.key] == $0.value }
            }
            return [reply(call, [.array("o", found.map(DBusValue.objectPath))])]
        case ("org.freedesktop.Secret.Collection", "CreateItem"):
            guard let collection = collections[path] else { throw Failure.noObject }
            guard collection.locked == false else { throw Failure.locked(path) }
            guard args.count == 3, let properties = args[0].dictionary, case .structure(let secret) = args[1], let replace = args[2].boolean,
                  let label = properties["org.freedesktop.Secret.Item.Label"]?.variant?.string,
                  let attributes = properties["org.freedesktop.Secret.Item.Attributes"]?.variant?.stringDictionary
            else { throw Failure.bad }
            let value = try open(secret)
            let existing = replace ? items.keys.sorted().first { items[$0]!.collection == path && items[$0]!.attributes == attributes } : nil
            let item = existing ?? { next += 1; return "\(path)/\(next)" }()
            items[item] = Item(collection: path, label: label, attributes: attributes, secret: value, contentType: secret[3].string ?? "")
            return [reply(call, [.objectPath(item), .objectPath("/")])]
        case ("org.freedesktop.Secret.Item", "GetSecret"):
            guard let item = items[path] else { throw Failure.noObject }
            guard collections[item.collection]?.locked == false else { throw Failure.locked(path) }
            guard let session = args.first?.objectPath, let cipher = sessions[session] else { throw Failure(name: "org.freedesktop.Secret.Error.NoSession", text: "no session") }
            let sealed = try cipher.seal(SecretBytes(copying: item.secret))
            _wire.append(sealed.value)
            return [reply(call, [.structure([.objectPath(session), .bytes(sealed.parameters), .bytes(sealed.value), .string(item.contentType)])])]
        case ("org.freedesktop.Secret.Item", "Delete"):
            guard let item = items[path] else { throw Failure.noObject }
            guard collections[item.collection]?.locked == false else { throw Failure.locked(path) }
            items[path] = nil
            return [reply(call, [.objectPath("/")])]
        default:
            throw Failure(name: "org.freedesktop.DBus.Error.UnknownMethod", text: "no \(call.interface ?? "").\(call.member ?? "") on \(path)")
        }
    }

    private func open(_ secret: [DBusValue]) throws -> [UInt8] {
        guard secret.count == 4, let session = secret[0].objectPath, let cipher = sessions[session], let parameters = secret[1].bytes, let value = secret[2].bytes else {
            throw Failure(name: "org.freedesktop.Secret.Error.NoSession", text: "no session")
        }
        _wire.append(value)
        return try cipher.open(parameters: parameters, value: value).withUnsafeBytes { Array($0) }
    }

    private func properties(of path: String) throws -> [String: DBusValue] {
        if path == Self.root { return ["Collections": .array("o", collections.keys.sorted().map(DBusValue.objectPath))] }
        if let collection = collections[path] {
            return ["Label": .string(collection.label), "Locked": .boolean(collection.locked),
                    "Items": .array("o", items.keys.sorted().filter { items[$0]!.collection == path }.map(DBusValue.objectPath))]
        }
        if let item = items[path] {
            let locked = collections[item.collection]?.locked ?? true
            return ["Label": .string(item.label), "Attributes": .stringDictionary(item.attributes), "Locked": .boolean(locked)]
        }
        throw Failure.noObject
    }

    private func serial() -> UInt32 {
        next += 1
        return UInt32(next)
    }

    private func reply(_ call: DBusMessage, _ body: [DBusValue]) -> DBusMessage {
        DBusMessage(kind: .methodReturn, serial: serial(), replySerial: call.serial, destination: ":1.42", sender: ":1.1", body: body)
    }

    private func error(_ call: DBusMessage, _ name: String, _ text: String) -> DBusMessage {
        DBusMessage(kind: .error, serial: serial(), errorName: name, replySerial: call.serial, destination: ":1.42", sender: ":1.1", body: [.string(text)])
    }
}

/// The fake service as a link: each message goes through the encoder and the decoder both ways, as on a socket. Nothing
/// to read is a timeout at once.
final class FakeDBusLink: DBusLink, @unchecked Sendable {
    let service: FakeSecretService
    private let lock = NSLock()
    private var queue: [DBusMessage] = []
    private(set) var closed = false

    init(_ service: FakeSecretService) { self.service = service }

    func send(_ message: DBusMessage) throws {
        let decoded = try DBusMessage.decode(try message.encoded())
        let answers = try service.handle(decoded).map { try DBusMessage.decode(try $0.encoded(bigEndian: true)) }
        lock.withLock { queue += answers }
    }

    func receive(until deadline: Date) throws -> DBusMessage? {
        lock.withLock { queue.isEmpty ? nil : queue.removeFirst() }
    }

    func close() { lock.withLock { closed = true } }
}
