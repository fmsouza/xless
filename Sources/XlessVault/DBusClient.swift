import Foundation

/// A connection to a D-Bus bus, authenticated, carrying whole messages (`UnixDBusLink` on Linux; a fake in tests).
public protocol DBusLink: AnyObject, Sendable {
    func send(_ message: DBusMessage) throws
    /// The next message, or nil when none came before `deadline`.
    func receive(until deadline: Date) throws -> DBusMessage?
    func close()
}

/// Method calls and signals over a `DBusLink`, one call at a time: each call waits for the reply that names its serial,
/// up to a timeout, and keeps the signals that come meanwhile for `waitForSignal`. Not for use from two threads at once
/// (its owner holds a lock).
final class DBusClient {
    static let bus = "org.freedesktop.DBus"

    private let link: any DBusLink
    private var serial: UInt32 = 0
    private var signals: [DBusMessage] = []
    /// How long a call waits for its reply, in seconds.
    let timeout: TimeInterval

    init(link: any DBusLink, timeout: TimeInterval) {
        self.link = link
        self.timeout = timeout
    }

    deinit { link.close() }

    /// `org.freedesktop.DBus.Hello`: the bus's first call, which gives the connection its name.
    func hello() throws {
        _ = try call(Self.bus, "/org/freedesktop/DBus", Self.bus, "Hello")
    }

    /// Calls `interface.member` on `path` of `destination`; the reply's values, or a `DBusError` (`.remote` for an error
    /// reply, `.timeout` when none came in time).
    func call(_ destination: String, _ path: String, _ interface: String, _ member: String, _ body: [DBusValue] = [],
              timeout: TimeInterval? = nil) throws -> [DBusValue] {
        serial &+= 1
        if serial == 0 { serial = 1 }
        let mine = serial
        try link.send(DBusMessage(kind: .methodCall, serial: mine, path: path, interface: interface, member: member, destination: destination, body: body))
        let seconds = timeout ?? self.timeout
        let deadline = Date(timeIntervalSinceNow: seconds)
        while true {
            guard let message = try link.receive(until: deadline) else {
                throw DBusError(.timeout, "\(destination) did not answer \(member) within \(Int(seconds.rounded(.up))) s")
            }
            switch message.kind {
            case .methodReturn where message.replySerial == mine: return message.body
            case .error where message.replySerial == mine: throw DBusError(.remote(message.errorName ?? ""), message.body.first?.string ?? "")
            case .signal: keep(message)
            default: continue // a reply to nothing of ours, or a call to us: there are none to answer
            }
        }
    }

    /// Asks the bus for the signals of `rule` (`type='signal',…`).
    func addMatch(_ rule: String) throws {
        _ = try call(Self.bus, "/org/freedesktop/DBus", Self.bus, "AddMatch", [.string(rule)])
    }

    /// The values of the first signal `member` of `interface` from `path`, kept or to come; `.timeout` after `timeout` seconds.
    func waitForSignal(path: String, interface: String, member: String, timeout: TimeInterval) throws -> [DBusValue] {
        func matches(_ m: DBusMessage) -> Bool { m.path == path && m.interface == interface && m.member == member }
        if let index = signals.firstIndex(where: matches) { return signals.remove(at: index).body }
        let deadline = Date(timeIntervalSinceNow: timeout)
        while let message = try link.receive(until: deadline) {
            if message.kind == .signal {
                if matches(message) { return message.body }
                keep(message)
            }
        }
        throw DBusError(.timeout, "no \(member) from \(path) within \(Int(timeout.rounded(.up))) s")
    }

    /// Signals for later, the latest 64 (the bus sends some unasked: NameAcquired).
    private func keep(_ signal: DBusMessage) {
        signals.append(signal)
        if signals.count > 64 { signals.removeFirst() }
    }

    func close() { link.close() }
}
