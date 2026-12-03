import Foundation
import XlessCore

/// A failure to talk D-Bus: no bus, a connection or message that went wrong, no answer in time, or an error the other
/// end replied with (`remote`, with its D-Bus error name). Its message never holds a value that was sent or received.
public struct DBusError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// There is no session bus to connect to (no address).
        case noBus
        /// The bus is there and refused or broke the connection.
        case connection
        /// Bytes that are not a D-Bus message xless reads, or a value out of range.
        case malformed
        /// No answer in time.
        case timeout
        /// The bus closed the connection.
        case closed
        /// An error reply, with its name (`org.freedesktop.DBus.Error.ServiceUnknown`).
        case remote(String)
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }

    public var description: String {
        if case .remote(let name) = kind { return message.isEmpty ? name : "\(name): \(message)" }
        return message
    }

    static func malformed(_ what: String) -> DBusError { DBusError(.malformed, "a D-Bus message xless cannot read (\(what))") }
}

/// A D-Bus value of the types the Secret Service uses (the D-Bus specification's marshalling; no Unix file descriptors
/// are passed). An array of bytes is `.bytes`, never an `.array("y", …)` of `.byte`s, so that a secret is one buffer.
public indirect enum DBusValue: Sendable, Equatable {
    case byte(UInt8)
    case boolean(Bool)
    case int16(Int16)
    case uint16(UInt16)
    case int32(Int32)
    case uint32(UInt32)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    /// `h`: an index into the message's file descriptors (read, never sent).
    case unixFD(UInt32)
    case string(String)
    case objectPath(String)
    case signature(String)
    /// `ay`.
    case bytes([UInt8])
    /// `a<element>`: the element's signature, and the elements, each of that signature.
    case array(String, [DBusValue])
    case structure([DBusValue])
    /// `{kv}`: only as an array's element.
    case dictEntry(DBusValue, DBusValue)
    case variant(DBusValue)

    public var signature: String {
        switch self {
        case .byte: "y"
        case .boolean: "b"
        case .int16: "n"
        case .uint16: "q"
        case .int32: "i"
        case .uint32: "u"
        case .int64: "x"
        case .uint64: "t"
        case .double: "d"
        case .unixFD: "h"
        case .string: "s"
        case .objectPath: "o"
        case .signature: "g"
        case .bytes: "ay"
        case .array(let element, _): "a" + element
        case .structure(let fields): "(" + fields.map(\.signature).joined() + ")"
        case .dictEntry(let key, let value): "{" + key.signature + value.signature + "}"
        case .variant: "v"
        }
    }

    /// `a{sv}`, sorted by key.
    public static func propertyDictionary(_ values: [String: DBusValue]) -> DBusValue {
        .array("{sv}", values.keys.sorted().map { .dictEntry(.string($0), .variant(values[$0]!)) })
    }

    /// `a{ss}`, sorted by key.
    public static func stringDictionary(_ values: [String: String]) -> DBusValue {
        .array("{ss}", values.keys.sorted().map { .dictEntry(.string($0), .string(values[$0]!)) })
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var objectPath: String? { if case .objectPath(let p) = self { p } else { nil } }
    public var boolean: Bool? { if case .boolean(let b) = self { b } else { nil } }
    public var variant: DBusValue? { if case .variant(let v) = self { v } else { nil } }

    public var bytes: [UInt8]? {
        switch self {
        case .bytes(let b): b
        case .array("y", let items): items.compactMap { if case .byte(let b) = $0 { b } else { nil } }
        default: nil
        }
    }

    public var array: [DBusValue]? {
        switch self {
        case .array(_, let items): items
        case .bytes(let b): b.map(DBusValue.byte)
        default: nil
        }
    }

    /// An `a{s…}`'s entries by key (the values as they are: variants for `a{sv}`); the first of a key wins.
    public var dictionary: [String: DBusValue]? {
        guard case .array(let element, let items) = self, element.hasPrefix("{s") else { return nil }
        var result: [String: DBusValue] = [:]
        for item in items {
            guard case .dictEntry(.string(let key), let value) = item else { return nil }
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    /// An `a{ss}`.
    public var stringDictionary: [String: String]? {
        guard let entries = dictionary else { return nil }
        var result: [String: String] = [:]
        for (key, value) in entries {
            guard let s = value.string else { return nil }
            result[key] = s
        }
        return result
    }
}

/// What D-Bus allows: an array of at most 64 MiB, a message of at most 128 MiB (xless reads at most `maximumMessage`),
/// signatures of at most 255 bytes nested at most 32 deep.
enum DBusLimits {
    static let maximumArray = 64 << 20
    static let maximumMessage = 64 << 20
    static let maximumDepth = 32
}

/// Single complete types of a signature.
enum DBusSignature {
    static func split(_ signature: Substring) throws -> [Substring] {
        var types: [Substring] = []
        var index = signature.startIndex
        while index < signature.endIndex {
            let end = try completeTypeEnd(signature, from: index, depth: 0)
            types.append(signature[index..<end])
            index = end
        }
        return types
    }

    private static func completeTypeEnd(_ s: Substring, from start: String.Index, depth: Int) throws -> String.Index {
        guard depth < DBusLimits.maximumDepth else { throw DBusError.malformed("a signature nested too deep") }
        guard start < s.endIndex else { throw DBusError.malformed("a signature that ends early") }
        let next = s.index(after: start)
        switch s[start] {
        case "y", "b", "n", "q", "i", "u", "x", "t", "d", "h", "s", "o", "g", "v": return next
        case "a": return try completeTypeEnd(s, from: next, depth: depth + 1)
        case "(":
            var index = next
            while index < s.endIndex, s[index] != ")" { index = try completeTypeEnd(s, from: index, depth: depth + 1) }
            guard index < s.endIndex, index != next else { throw DBusError.malformed("a struct signature") }
            return s.index(after: index)
        case "{":
            guard next < s.endIndex, "ybnqiuxtdhsog".contains(s[next]) else { throw DBusError.malformed("a dict entry's key") }
            let value = try completeTypeEnd(s, from: s.index(after: next), depth: depth + 1)
            guard value < s.endIndex, s[value] == "}" else { throw DBusError.malformed("a dict entry signature") }
            return s.index(after: value)
        default: throw DBusError.malformed("the type code \(s[start])")
        }
    }

    static func alignment(_ code: Character?) -> Int {
        switch code {
        case "n", "q": 2
        case "b", "i", "u", "h", "s", "o", "a": 4
        case "x", "t", "d", "(", "{": 8
        default: 1
        }
    }
}

/// Marshals values, aligned from the start of what it writes (a message's header, or its body, which starts on 8).
struct DBusEncoder {
    private(set) var bytes: [UInt8] = []
    let bigEndian: Bool

    init(bigEndian: Bool = false) { self.bigEndian = bigEndian }

    mutating func pad(_ alignment: Int) {
        while bytes.count % alignment != 0 { bytes.append(0) }
    }

    mutating func append(_ bytes: [UInt8]) { self.bytes += bytes }

    private mutating func integer<T: FixedWidthInteger>(_ value: T) {
        pad(MemoryLayout<T>.size)
        let ordered = bigEndian ? value.bigEndian : value.littleEndian
        withUnsafeBytes(of: ordered) { bytes += $0 }
    }

    mutating func write(_ value: DBusValue) throws {
        switch value {
        case .byte(let b): bytes.append(b)
        case .boolean(let b): integer(UInt32(b ? 1 : 0))
        case .int16(let v): integer(v)
        case .uint16(let v): integer(v)
        case .int32(let v): integer(v)
        case .uint32(let v), .unixFD(let v): integer(v)
        case .int64(let v): integer(v)
        case .uint64(let v): integer(v)
        case .double(let v): integer(v.bitPattern)
        case .string(let s), .objectPath(let s):
            let utf8 = Array(s.utf8)
            guard !utf8.contains(0), utf8.count < DBusLimits.maximumArray else { throw DBusError.malformed("a string with a NUL, or too long") }
            integer(UInt32(utf8.count))
            bytes += utf8
            bytes.append(0)
        case .signature(let s):
            let utf8 = Array(s.utf8)
            guard utf8.count <= 255 else { throw DBusError.malformed("a signature longer than 255 bytes") }
            bytes.append(UInt8(utf8.count))
            bytes += utf8
            bytes.append(0)
        case .bytes(let b):
            guard b.count <= DBusLimits.maximumArray else { throw DBusError.malformed("an array larger than 64 MiB") }
            integer(UInt32(b.count))
            bytes += b
        case .array(let element, let items):
            integer(UInt32(0))
            let lengthAt = bytes.count - 4
            pad(DBusSignature.alignment(element.first))
            let start = bytes.count
            for item in items {
                guard item.signature == element else { throw DBusError.malformed("an element of signature \(item.signature) in an array of \(element)") }
                try write(item)
            }
            let length = bytes.count - start
            guard length <= DBusLimits.maximumArray else { throw DBusError.malformed("an array larger than 64 MiB") }
            let ordered = bigEndian ? UInt32(length).bigEndian : UInt32(length).littleEndian
            withUnsafeBytes(of: ordered) { for (i, b) in $0.enumerated() { bytes[lengthAt + i] = b } }
        case .structure(let fields):
            guard !fields.isEmpty else { throw DBusError.malformed("an empty struct") }
            pad(8)
            for field in fields { try write(field) }
        case .dictEntry(let key, let value):
            pad(8)
            try write(key)
            try write(value)
        case .variant(let inner):
            try write(.signature(inner.signature))
            try write(inner)
        }
    }

    /// Zeroes what was written (a message that held a secret in clear).
    mutating func wipe() {
        bytes.withUnsafeMutableBytes { SecretBytes.zero($0) }
    }
}

/// Reads values from a message's bytes, with every length and offset checked.
struct DBusDecoder {
    let bytes: [UInt8]
    var offset: Int
    let bigEndian: Bool

    private mutating func align(_ alignment: Int) throws {
        let padding = (alignment - offset % alignment) % alignment
        guard offset + padding <= bytes.count else { throw DBusError.malformed("it ends in padding") }
        offset += padding
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - offset else { throw DBusError.malformed("it ends early") }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    private mutating func integer<T: FixedWidthInteger>(_: T.Type) throws -> T {
        try align(MemoryLayout<T>.size)
        var value: T = 0
        for byte in try take(MemoryLayout<T>.size) { value = value << 8 | T(byte) }
        // Read big-endian above; swapped for a little-endian message.
        return bigEndian ? value : value.byteSwapped
    }

    private mutating func text() throws -> String {
        let length = Int(try integer(UInt32.self))
        let utf8 = try take(length)
        guard try take(1).first == 0, !utf8.contains(0), let s = String(validUTF8: utf8) else { throw DBusError.malformed("a string") }
        return s
    }

    private mutating func signatureText() throws -> String {
        let length = Int(try take(1).first!)
        let utf8 = try take(length)
        guard try take(1).first == 0, let s = String(validUTF8: utf8) else { throw DBusError.malformed("a signature") }
        return s
    }

    /// One value of `type`, a single complete type.
    mutating func read(_ type: Substring, depth: Int = 0) throws -> DBusValue {
        guard depth < DBusLimits.maximumDepth * 2, let code = type.first else { throw DBusError.malformed("values nested too deep") }
        switch code {
        case "y": return .byte(try take(1).first!)
        case "b":
            switch try integer(UInt32.self) {
            case 0: return .boolean(false)
            case 1: return .boolean(true)
            default: throw DBusError.malformed("a boolean that is neither 0 nor 1")
            }
        case "n": return .int16(try integer(Int16.self))
        case "q": return .uint16(try integer(UInt16.self))
        case "i": return .int32(try integer(Int32.self))
        case "u": return .uint32(try integer(UInt32.self))
        case "h": return .unixFD(try integer(UInt32.self))
        case "x": return .int64(try integer(Int64.self))
        case "t": return .uint64(try integer(UInt64.self))
        case "d": return .double(Double(bitPattern: try integer(UInt64.self)))
        case "s": return .string(try text())
        case "o": return .objectPath(try text())
        case "g": return .signature(try signatureText())
        case "v":
            let signature = try signatureText()
            let types = try DBusSignature.split(Substring(signature))
            guard types.count == 1 else { throw DBusError.malformed("a variant of \(types.count) types") }
            return .variant(try read(types[0], depth: depth + 1))
        case "a":
            let length = Int(try integer(UInt32.self))
            guard length <= DBusLimits.maximumArray else { throw DBusError.malformed("an array larger than 64 MiB") }
            let element = type.dropFirst()
            try align(DBusSignature.alignment(element.first))
            guard length <= bytes.count - offset else { throw DBusError.malformed("an array that ends after the message") }
            let end = offset + length
            if element == "y" { return .bytes(Array(try take(length))) }
            var items: [DBusValue] = []
            while offset < end { items.append(try read(element, depth: depth + 1)) }
            guard offset == end else { throw DBusError.malformed("an array whose elements overrun it") }
            return .array(String(element), items)
        case "(":
            try align(8)
            let fields = try DBusSignature.split(type.dropFirst().dropLast())
            return .structure(try fields.map { try read($0, depth: depth + 1) })
        case "{":
            try align(8)
            let parts = try DBusSignature.split(type.dropFirst().dropLast())
            guard parts.count == 2 else { throw DBusError.malformed("a dict entry") }
            return .dictEntry(try read(parts[0], depth: depth + 1), try read(parts[1], depth: depth + 1))
        default: throw DBusError.malformed("the type code \(code)")
        }
    }
}

/// A D-Bus message: a method call, its return or error, or a signal.
public struct DBusMessage: Sendable, Equatable {
    public enum Kind: UInt8, Sendable {
        case methodCall = 1, methodReturn = 2, error = 3, signal = 4
    }

    public var kind: Kind
    public var flags: UInt8 = 0
    public var serial: UInt32 = 0
    public var path: String? = nil
    public var interface: String? = nil
    public var member: String? = nil
    public var errorName: String? = nil
    public var replySerial: UInt32? = nil
    public var destination: String? = nil
    public var sender: String? = nil
    public var body: [DBusValue] = []

    public var signature: String { body.map(\.signature).joined() }

    private enum Field: UInt8 {
        case path = 1, interface, member, errorName, replySerial, destination, sender, signature, unixFDs
    }

    /// The whole message, little-endian unless `bigEndian` (which only tests need: a peer may send either).
    public func encoded(bigEndian: Bool = false) throws -> [UInt8] {
        var bodyBytes = DBusEncoder(bigEndian: bigEndian)
        defer { bodyBytes.wipe() }
        for value in body { try bodyBytes.write(value) }
        var fields: [DBusValue] = []
        func field(_ code: Field, _ value: DBusValue?) {
            if let value { fields.append(.structure([.byte(code.rawValue), .variant(value)])) }
        }
        field(.path, path.map(DBusValue.objectPath))
        field(.interface, interface.map(DBusValue.string))
        field(.member, member.map(DBusValue.string))
        field(.errorName, errorName.map(DBusValue.string))
        field(.replySerial, replySerial.map(DBusValue.uint32))
        field(.destination, destination.map(DBusValue.string))
        field(.sender, sender.map(DBusValue.string))
        if !body.isEmpty { field(.signature, .signature(signature)) }
        var message = DBusEncoder(bigEndian: bigEndian)
        message.append([bigEndian ? UInt8(ascii: "B") : UInt8(ascii: "l"), kind.rawValue, flags, 1])
        try message.write(.uint32(UInt32(bodyBytes.bytes.count)))
        try message.write(.uint32(serial))
        try message.write(.array("(yv)", fields))
        message.pad(8)
        message.append(bodyBytes.bytes)
        guard message.bytes.count <= DBusLimits.maximumMessage else { throw DBusError.malformed("a message larger than 64 MiB") }
        return message.bytes
    }

    /// The length of the whole message whose first 16 bytes are `header`.
    public static func length(ofHeader header: [UInt8]) throws -> Int {
        guard header.count >= 16 else { throw DBusError.malformed("a header shorter than 16 bytes") }
        let big: Bool
        switch header[0] {
        case UInt8(ascii: "l"): big = false
        case UInt8(ascii: "B"): big = true
        default: throw DBusError.malformed("byte order \(header[0])")
        }
        guard header[3] == 1 else { throw DBusError.malformed("protocol version \(header[3])") }
        func u32(_ at: Int) -> Int {
            let bytes = Array(header[at..<(at + 4)])
            let ordered: [UInt8] = big ? bytes : Array(bytes.reversed())
            return Int(ordered.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        let body = u32(4), fields = u32(12)
        guard body <= DBusLimits.maximumMessage, fields <= DBusLimits.maximumArray else { throw DBusError.malformed("a message larger than 64 MiB") }
        let total = (16 + fields + 7) / 8 * 8 + body
        guard total <= DBusLimits.maximumMessage else { throw DBusError.malformed("a message larger than 64 MiB") }
        return total
    }

    public static func decode(_ bytes: [UInt8]) throws -> DBusMessage {
        guard try length(ofHeader: Array(bytes.prefix(16))) == bytes.count else { throw DBusError.malformed("a length that is not the message's") }
        let big = bytes[0] == UInt8(ascii: "B")
        guard let kind = Kind(rawValue: bytes[1]) else { throw DBusError.malformed("message type \(bytes[1])") }
        var decoder = DBusDecoder(bytes: bytes, offset: 4, bigEndian: big)
        guard case .uint32(let bodyLength) = try decoder.read("u"), case .uint32(let serial) = try decoder.read("u"), serial != 0,
              case .array(_, let fields) = try decoder.read("a(yv)")
        else { throw DBusError.malformed("its header") }
        var message = DBusMessage(kind: kind, flags: bytes[2], serial: serial)
        var signature = ""
        for field in fields {
            guard case .structure(let pair) = field, case .byte(let code) = pair[0], let value = pair[1].variant else { throw DBusError.malformed("a header field") }
            switch (Field(rawValue: code), value) {
            case (.path, .objectPath(let v)): message.path = v
            case (.interface, .string(let v)): message.interface = v
            case (.member, .string(let v)): message.member = v
            case (.errorName, .string(let v)): message.errorName = v
            case (.replySerial, .uint32(let v)): message.replySerial = v
            case (.destination, .string(let v)): message.destination = v
            case (.sender, .string(let v)): message.sender = v
            case (.signature, .signature(let v)): signature = v
            case (.unixFDs, .uint32(let v)): guard v == 0 else { throw DBusError.malformed("file descriptors, which xless does not take") }
            case (nil, _): continue // a field of a later version of the protocol
            default: throw DBusError.malformed("header field \(code) of type \(value.signature)")
            }
        }
        let bodyStart = (decoder.offset + 7) / 8 * 8
        guard bodyStart + Int(bodyLength) == bytes.count else { throw DBusError.malformed("a body length that is not the message's") }
        decoder.offset = bodyStart
        message.body = try DBusSignature.split(Substring(signature)).map { try decoder.read($0) }
        guard decoder.offset == bytes.count else { throw DBusError.malformed("bytes after the body") }
        switch kind {
        case .methodCall: guard message.path != nil, message.member != nil else { throw DBusError.malformed("a call without a path or member") }
        case .methodReturn: guard message.replySerial != nil else { throw DBusError.malformed("a return without a reply serial") }
        case .error: guard message.replySerial != nil, message.errorName != nil else { throw DBusError.malformed("an error without a name or reply serial") }
        case .signal: guard message.path != nil, message.interface != nil, message.member != nil else { throw DBusError.malformed("a signal without a path, interface or member") }
        }
        return message
    }
}

/// Where a bus listens, of what xless can connect to: a Unix socket by path, or (Linux) in the abstract namespace.
public enum DBusAddress: Sendable, Equatable {
    case path(String)
    case abstract(String)

    /// The `unix:` addresses of a D-Bus address list (`unix:path=/run/user/1000/bus`, `unix:abstract=/tmp/dbus-…,guid=…`),
    /// in order; others (tcp, launchd, `unix:tmpdir=`, which only a server listens on) are left out.
    public static func parse(_ text: String) -> [DBusAddress] {
        text.split(separator: ";").compactMap { entry -> DBusAddress? in
            guard entry.hasPrefix("unix:") else { return nil }
            var keys: [String: String] = [:]
            for pair in entry.dropFirst(5).split(separator: ",") {
                guard let equals = pair.firstIndex(of: "="), let value = unescape(pair[pair.index(after: equals)...]) else { return nil }
                keys[String(pair[..<equals])] = value
            }
            if let path = keys["path"], path.hasPrefix("/") { return .path(path) }
            if let name = keys["abstract"], !name.isEmpty { return .abstract(name) }
            return nil
        }
    }

    private static func unescape(_ value: Substring) -> String? {
        var bytes: [UInt8] = []
        var utf8 = value.utf8.makeIterator()
        while let byte = utf8.next() {
            guard byte == UInt8(ascii: "%") else { bytes.append(byte); continue }
            guard let high = utf8.next(), let low = utf8.next(), let value = UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(value)
        }
        guard !bytes.contains(0) else { return nil }
        return String(validUTF8: bytes)
    }

    /// The session bus: `DBUS_SESSION_BUS_ADDRESS`, else `$XDG_RUNTIME_DIR/bus` when it is there (systemd's user bus);
    /// nil when there is neither. `source` names where the addresses came from, for messages.
    public static func session(env: [String: String], exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) })
        -> (addresses: [DBusAddress], source: String)? {
        if let address = env["DBUS_SESSION_BUS_ADDRESS"], !address.isEmpty {
            return (parse(address), "DBUS_SESSION_BUS_ADDRESS")
        }
        if let runtime = env["XDG_RUNTIME_DIR"], runtime.hasPrefix("/"), exists(runtime + "/bus") {
            return ([.path(runtime + "/bus")], "$XDG_RUNTIME_DIR/bus")
        }
        return nil
    }
}

extension String {
    /// `bytes` as a string when they are UTF-8, else nil: the standard library's `String(validating:as:)` needs macOS 15,
    /// and xless runs on macOS 14.
    init?<Bytes: Collection>(validUTF8 bytes: Bytes) where Bytes.Element == UInt8 {
        guard Self.isValidUTF8(bytes) else { return nil }
        self.init(decoding: bytes, as: UTF8.self)
    }

    /// Whether `bytes` are UTF-8 (no overlong form, surrogate or value past U+10FFFF), without making a string of them:
    /// for a secret, which a string would copy where nothing zeroes it.
    static func isValidUTF8<Bytes: Collection>(_ bytes: Bytes) -> Bool where Bytes.Element == UInt8 {
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }
}
