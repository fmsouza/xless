import Foundation
import XlessASC

/// A ZIP archive read in Swift, with no `unzip` and no zlib, so that `xless release check` reads an `.ipa` on every
/// system xless runs on. Only what an `.ipa` uses: entries stored (method 0) or deflated (method 8), not encrypted, in
/// an archive of one disk without ZIP64. A deflated entry is decoded by `GzipDecoder` (XlessASC), which checks it
/// against the CRC-32 and length the archive gives.
public struct ZipArchive {
    public struct Problem: Error, CustomStringConvertible, Equatable {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    struct Entry {
        var method: UInt16
        var flags: UInt16
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localOffset: Int
        var isLink: Bool
    }

    let data: Data
    let entries: [String: Entry]
    /// Every entry's name, in the archive's order.
    public let names: [String]

    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        let d = data
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= d.count else { throw Problem("the archive is cut short") }
            return Int(d[d.startIndex + at]) | Int(d[d.startIndex + at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int { try u16(at) | (u16(at + 2) << 16) }

        // The end of central directory record: within the last 22 + 65535 bytes.
        guard d.count >= 22 else { throw Problem("it is not a ZIP archive (too short)") }
        var end = d.count - 22
        let lowest = max(0, d.count - 22 - 65535)
        while end >= lowest, try u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= lowest else { throw Problem("it is not a ZIP archive (no end of central directory)") }
        let count = try u16(end + 10), size = try u32(end + 12), offset = try u32(end + 16)
        guard try u16(end + 4) == 0, try u16(end + 6) == 0 else { throw Problem("the archive spans several disks") }
        guard count != 0xFFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else {
            throw Problem("the archive is a ZIP64 archive, which xless does not read")
        }
        guard offset + size <= end else { throw Problem("the archive's central directory is outside it") }

        var entries: [String: Entry] = [:]
        var names: [String] = []
        var at = offset
        for _ in 0..<count {
            guard try u32(at) == 0x0201_4b50 else { throw Problem("the archive's central directory is corrupt") }
            let nameLength = try u16(at + 28), extraLength = try u16(at + 30), commentLength = try u16(at + 32)
            guard at + 46 + nameLength <= d.count else { throw Problem("the archive is cut short") }
            let start = d.startIndex + at + 46
            let name = String(decoding: d[start..<start + nameLength], as: UTF8.self)
            let mode = try u32(at + 38) >> 16
            let entry = Entry(method: UInt16(try u16(at + 10)), flags: UInt16(try u16(at + 8)), crc: UInt32(try u32(at + 16)),
                              compressedSize: try u32(at + 20), size: try u32(at + 24), localOffset: try u32(at + 42),
                              isLink: mode & 0o170000 == 0o120000)
            if entries[name] == nil { names.append(name) }
            entries[name] = entry
            at += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
        self.names = names
    }

    /// The bytes of the entry `name`; nil when there is no such entry, or it is a directory or a symbolic link.
    /// - Parameter maxSize: an entry larger than this is refused.
    public func read(_ name: String, maxSize: Int = 1 << 31) throws -> Data? {
        guard let e = entries[name], !name.hasSuffix("/"), !e.isLink else { return nil }
        guard e.flags & 1 == 0 else { throw Problem("\(name) is encrypted") }
        guard e.size <= maxSize else { throw Problem("\(name) is larger than \(maxSize) bytes") }
        let d = data
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= d.count else { throw Problem("the archive is cut short") }
            return Int(d[d.startIndex + at]) | Int(d[d.startIndex + at + 1]) << 8
        }
        guard e.localOffset + 30 <= d.count, try u16(e.localOffset) | (u16(e.localOffset + 2) << 16) == 0x0403_4b50 else {
            throw Problem("\(name): the archive's local header is corrupt")
        }
        let start = try e.localOffset + 30 + u16(e.localOffset + 26) + u16(e.localOffset + 28)
        guard start + e.compressedSize <= d.count else { throw Problem("\(name) is cut short") }
        let raw = d[(d.startIndex + start)..<(d.startIndex + start + e.compressedSize)]
        switch e.method {
        case 0:
            guard e.compressedSize == e.size else { throw Problem("\(name): a stored entry whose sizes differ") }
            let out = Data(raw)
            guard CRC32.checksum(out) == e.crc else { throw Problem("\(name) is corrupt (CRC-32 mismatch)") }
            return out
        case 8:
            return try Self.inflate(raw, crc: e.crc, size: e.size, name: name)
        default:
            throw Problem("\(name) is compressed with method \(e.method), which xless does not read")
        }
    }

    /// Raw deflate data decoded as the one member of a gzip stream made around it: gzip's trailer is the CRC-32 and the
    /// length the archive gives, so `GzipDecoder` checks both.
    static func inflate(_ raw: Data, crc: UInt32, size: Int, name: String) throws -> Data {
        var out = Data()
        out.reserveCapacity(min(size, 64 << 20))   // the archive says the size; memory follows what really comes
        var decoder = GzipDecoder { piece in
            guard out.count + piece.count <= size else { throw Problem("\(name) is larger than the archive says") }
            out.append(piece)
        }
        var trailer = Data()
        for v in [crc, UInt32(truncatingIfNeeded: size)] { withUnsafeBytes(of: v.littleEndian) { trailer.append(contentsOf: $0) } }
        do {
            try decoder.write(Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF]))
            try decoder.write(raw)
            try decoder.write(trailer)
            try decoder.finish()
        } catch let e as Problem { throw e } catch {
            throw Problem("\(name) is corrupt (\(error))")
        }
        return out
    }
}
