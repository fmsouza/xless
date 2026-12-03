#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import XlessCore

#if canImport(Glibc)
private let streamSocket = Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue)
#else
private let streamSocket = SOCK_STREAM | SOCK_CLOEXEC
#endif
/// MSG_NOSIGNAL: a bus that went away is an error, not a SIGPIPE.
private let noSignal: Int32 = 0x4000

private func sendBytes(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Int { send(fd, bytes.baseAddress, bytes.count, noSignal) }
private func closeDescriptor(_ fd: Int32) { _ = close(fd) }

/// The session bus over its Unix socket (a path, or a name in Linux's abstract namespace), authenticated with SASL
/// EXTERNAL (the kernel tells the bus who xless is: no password, no cookie file). Every wait has a deadline. The bytes
/// it reads and writes are zeroed once a message is made of them or sent.
final class UnixDBusLink: DBusLink, @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private var buffer: [UInt8] = []
    let shown: String

    private init(fd: Int32, shown: String) {
        self.fd = fd
        self.shown = shown
    }

    deinit { close() }

    /// The session bus (`DBusAddress.session`): the first of its addresses that connects and authenticates.
    static func session(env: [String: String], timeout: TimeInterval) throws -> UnixDBusLink {
        guard let found = DBusAddress.session(env: env) else {
            throw DBusError(.noBus, "DBUS_SESSION_BUS_ADDRESS is not set, and there is no $XDG_RUNTIME_DIR/bus")
        }
        guard !found.addresses.isEmpty else { throw DBusError(.noBus, "\(found.source) has no unix:path= or unix:abstract= address") }
        var failures: [String] = []
        for address in found.addresses {
            do { return try connect(address, timeout: timeout) } catch let e as DBusError { failures.append(e.message) }
        }
        throw DBusError(.connection, failures.joined(separator: "; "))
    }

    static func connect(_ address: DBusAddress, timeout: TimeInterval) throws -> UnixDBusLink {
        let (name, abstract): (String, Bool) = switch address {
        case .path(let path): (path, false)
        case .abstract(let name): (name, true)
        }
        let shown = abstract ? "unix:abstract=\(name)" : name
        let bytes = Array(name.utf8)
        var socketAddress = sockaddr_un()
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        guard bytes.count + 1 <= MemoryLayout.size(ofValue: socketAddress.sun_path) else {
            throw DBusError(.connection, "the session bus address \(shown) is too long for a socket")
        }
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { raw in
            // A path ends with a NUL; an abstract name starts with one.
            for (i, byte) in bytes.enumerated() { raw[abstract ? i + 1 : i] = byte }
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count + 1)
        let fd = socket(AF_UNIX, streamSocket, 0)
        guard fd >= 0 else { throw DBusError(.connection, "cannot make a socket: \(String(cString: strerror(errno)))") }
        let link = UnixDBusLink(fd: fd, shown: shown)
        // A write that blocks (a bus that reads nothing) stops after the timeout too.
        var limit = timeval(tv_sec: .init(timeout), tv_usec: .init((timeout - timeout.rounded(.down)) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &socketAddress) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketConnect(fd, $0, length) } }
        guard connected == 0 else {
            let why = String(cString: strerror(errno))
            link.close()
            throw DBusError(.connection, "cannot connect to the session bus at \(shown): \(why)")
        }
        do { try link.authenticate(until: Date(timeIntervalSinceNow: timeout)) } catch {
            link.close()
            throw error
        }
        return link
    }

    /// SASL EXTERNAL with this process's user ID, then BEGIN.
    private func authenticate(until deadline: Date) throws {
        let uid = String(getuid()).utf8.map { String(format: "%02x", $0) }.joined()
        try write([0] + Array("AUTH EXTERNAL \(uid)\r\n".utf8))
        let answer = try line(until: deadline)
        guard answer.hasPrefix("OK ") else {
            throw DBusError(.connection, "the session bus at \(shown) did not accept xless as your user (it answered \(answer.prefix(60)))")
        }
        try write(Array("BEGIN\r\n".utf8))
    }

    private func line(until deadline: Date) throws -> String {
        while true {
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")), end > 0, buffer[end - 1] == UInt8(ascii: "\r") {
                defer { buffer.removeFirst(end + 1) }
                return String(decoding: buffer[0..<(end - 1)], as: UTF8.self)
            }
            guard buffer.count < 1024 else { throw DBusError(.connection, "the session bus at \(shown) sent a line too long while authenticating") }
            guard try readMore(until: deadline) else { throw DBusError(.timeout, "the session bus at \(shown) did not answer xless's authentication") }
        }
    }

    func send(_ message: DBusMessage) throws {
        var bytes = try message.encoded()
        defer { bytes.withUnsafeMutableBytes { SecretBytes.zero($0) } }
        try lock.withLock { try write(bytes) }
    }

    private func write(_ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            guard fd >= 0 else { throw DBusError(.closed, "the connection to the session bus is closed") }
            let n = bytes.withUnsafeBytes { sendBytes(fd, UnsafeRawBufferPointer(rebasing: $0[sent...])) }
            if n < 0 {
                let e = errno
                if e == EINTR { continue }
                if e == EAGAIN || e == EWOULDBLOCK { throw DBusError(.timeout, "the session bus at \(shown) took nothing for too long") }
                throw DBusError(.closed, "cannot write to the session bus at \(shown): \(String(cString: strerror(e)))")
            }
            sent += n
        }
    }

    func receive(until deadline: Date) throws -> DBusMessage? {
        try lock.withLock {
            while buffer.count < 16 { guard try readMore(until: deadline) else { return nil } }
            let total = try DBusMessage.length(ofHeader: Array(buffer[0..<16]))
            while buffer.count < total { guard try readMore(until: deadline) else { return nil } }
            var bytes = Array(buffer[0..<total])
            defer { bytes.withUnsafeMutableBytes { SecretBytes.zero($0) } }
            buffer.withUnsafeMutableBytes { SecretBytes.zero(UnsafeMutableRawBufferPointer(rebasing: $0[0..<total])) }
            buffer.removeFirst(total)
            return try DBusMessage.decode(bytes)
        }
    }

    /// Reads what there is, waiting until `deadline` at most; false when nothing came in time. A partial message stays
    /// in the buffer for the next call.
    private func readMore(until deadline: Date) throws -> Bool {
        guard fd >= 0 else { throw DBusError(.closed, "the connection to the session bus is closed") }
        let wait = max(0, min(deadline.timeIntervalSinceNow, 3600))
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&poller, 1, Int32((wait * 1000).rounded(.up)))
        if ready < 0 {
            if errno == EINTR { return deadline.timeIntervalSinceNow > 0 }
            throw DBusError(.closed, "cannot wait for the session bus: \(String(cString: strerror(errno)))")
        }
        if ready == 0 { return false }
        var chunk = [UInt8](repeating: 0, count: 65536)
        defer { chunk.withUnsafeMutableBytes { SecretBytes.zero($0) } }
        let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n == 0 { throw DBusError(.closed, "the session bus at \(shown) closed the connection") }
        if n < 0 {
            if errno == EINTR || errno == EAGAIN { return true }
            throw DBusError(.closed, "cannot read from the session bus at \(shown): \(String(cString: strerror(errno)))")
        }
        buffer += chunk[0..<n]
        return true
    }

    func close() {
        lock.withLock {
            if fd >= 0 { closeDescriptor(fd) }
            fd = -1
            buffer.withUnsafeMutableBytes { SecretBytes.zero($0) }
            buffer = []
        }
    }
}

private func socketConnect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 { connect(fd, address, length) }
#endif
