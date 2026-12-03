#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

/// A session bus of one test on a real Unix socket (a path, or a name in the abstract namespace): it takes SASL EXTERNAL
/// for this user only, then hands each message to a `FakeSecretService` and writes back its answers; or never answers.
private final class FakeBus: @unchecked Sendable {
    enum Mode { case answer, reject, silent }
    let address: DBusAddress
    let service: FakeSecretService
    let mode: Mode
    private let listener: Int32
    private let dir: URL

    init(service: FakeSecretService = FakeSecretService(), abstract: Bool = false, mode: Mode = .answer) throws {
        self.service = service
        self.mode = mode
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-bus-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = abstract ? "xless-test-\(UUID().uuidString)" : dir.appendingPathComponent("bus").path
        address = abstract ? .abstract(name) : .path(name)
        #if canImport(Glibc)
        listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        var socketAddress = sockaddr_un()
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(name.utf8)
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[abstract ? i + 1 : i] = b } }
        let length = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count + 1)
        let bound = withUnsafePointer(to: &socketAddress) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) } }
        guard bound == 0, listen(listener, 4) == 0 else { throw DBusError(.connection, "cannot listen: \(String(cString: strerror(errno)))") }
        let thread = Thread { [self] in serve() }
        thread.start()
    }

    var environment: [String: String] {
        switch address {
        case .path(let p): ["DBUS_SESSION_BUS_ADDRESS": "unix:path=\(p)", "DISPLAY": ":0"]
        case .abstract(let a): ["DBUS_SESSION_BUS_ADDRESS": "unix:abstract=\(a),guid=0123456789abcdef", "DISPLAY": ":0"]
        }
    }

    func stop() {
        shutdown(listener, Int32(SHUT_RDWR))
        _ = close(listener)
        try? FileManager.default.removeItem(at: dir)
    }

    private func serve() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            Thread { [self] in connection(fd) }.start()
        }
    }

    private func connection(_ fd: Int32) {
        defer { _ = close(fd) }
        var buffer: [UInt8] = []
        func more() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            guard n > 0 else { return false }
            buffer += chunk[0..<n]
            return true
        }
        func line() -> String? {
            while true {
                if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    defer { buffer.removeFirst(end + 1) }
                    return String(decoding: buffer[0..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard more() else { return nil }
            }
        }
        func put(_ bytes: [UInt8]) { _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
        while buffer.isEmpty { guard more() else { return } }
        guard buffer.removeFirst() == 0, let auth = line() else { return }
        let me = String(getuid()).utf8.map { String(format: "%02x", $0) }.joined()
        guard mode != .reject, auth == "AUTH EXTERNAL \(me)" else {
            put(Array("REJECTED EXTERNAL\r\n".utf8))
            return
        }
        put(Array("OK 0123456789abcdef0123456789abcdef\r\n".utf8))
        guard line() == "BEGIN" else { return }
        while true {
            while buffer.count < 16 { guard more() else { return } }
            guard let total = try? DBusMessage.length(ofHeader: Array(buffer[0..<16])) else { return }
            while buffer.count < total { guard more() else { return } }
            guard let message = try? DBusMessage.decode(Array(buffer[0..<total])) else { return }
            buffer.removeFirst(total)
            if mode == .silent { continue }
            for answer in service.handle(message) { put((try? answer.encoded()) ?? []) }
        }
    }
}

@Suite struct DBusSocketTests {
    @Test func theSessionBusIsReachedByPathAndCarriesALargeSecretBothWays() throws {
        let bus = try FakeBus()
        defer { bus.stop() }
        let env = bus.environment
        let store = NativeSecretStore(items: SecretServiceStore(collection: nil, allowPlain: false, env: env, connect: { try UnixDBusLink.session(env: env, timeout: 5) }))
        let big = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) } // several reads and writes on the socket
        try store.update(reason: "t") { _ in [.add(name: "XLESS_BIG", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(copying: big))] }
        let catalog = try store.existingCatalog()
        #expect(try store.secret(catalog.entries[0], in: catalog, reason: "t") == SecretBytes(copying: big))
        #expect(bus.service.calls.prefix(2) == ["Hello", "OpenSession"])
    }

    @Test func anAbstractAddressAsDbusRunSessionGivesWorks() throws {
        let bus = try FakeBus(abstract: true)
        defer { bus.stop() }
        let link = try UnixDBusLink.session(env: bus.environment, timeout: 5)
        let client = DBusClient(link: link, timeout: 5)
        try client.hello()
        #expect(try client.call("org.freedesktop.secrets", "/org/freedesktop/secrets", "org.freedesktop.Secret.Service", "ReadAlias", [.string("default")])
            == [.objectPath("/org/freedesktop/secrets/collection/login")])
    }

    @Test func aBusThatRefusesXlessIsAConnectionError() throws {
        let bus = try FakeBus(mode: .reject)
        defer { bus.stop() }
        let error = #expect(throws: DBusError.self) { try UnixDBusLink.session(env: bus.environment, timeout: 5) }
        #expect(error?.kind == .connection)
        #expect(error?.message.contains("did not accept xless") == true)
    }

    @Test func aBusThatNeverAnswersTimesOut() throws {
        let bus = try FakeBus(mode: .silent)
        defer { bus.stop() }
        let env = bus.environment
        let store = SecretServiceStore(collection: nil, allowPlain: false, env: env, connect: { try UnixDBusLink.session(env: env, timeout: 5) }, callTimeout: 0.3)
        let started = Date()
        let error = #expect(throws: VaultError.self) { try store.items() }
        #expect(error?.cause.contains("did not answer") == true)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aBusAddressWithNothingThereIsAConnectionError() throws {
        let missing = "/nonexistent-\(UUID().uuidString)/bus"
        let error = #expect(throws: DBusError.self) { try UnixDBusLink.session(env: ["DBUS_SESSION_BUS_ADDRESS": "unix:path=\(missing)"], timeout: 1) }
        #expect(error?.kind == .connection)
        #expect(error?.message.contains(missing) == true)
        let none = #expect(throws: DBusError.self) { try UnixDBusLink.session(env: [:], timeout: 1) }
        #expect(none?.kind == .noBus)
    }
}
#endif
