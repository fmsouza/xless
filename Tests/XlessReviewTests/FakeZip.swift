import Foundation
import XlessASC

/// A ZIP archive made up for a test. A deflated entry is written as deflate's stored blocks (a valid deflate stream that
/// any reader inflates), unless its raw deflate bytes are given.
struct FakeZip {
    struct Entry {
        var name: String
        var data: Data
        var deflate = true
        var raw: Data? = nil
        var link = false
    }

    var entries: [Entry] = []

    mutating func add(_ name: String, _ data: Data, deflate: Bool = true) { entries.append(Entry(name: name, data: data, deflate: deflate)) }
    mutating func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }

    /// Deflate's stored blocks around `data`.
    static func storedDeflate(_ data: Data) -> Data {
        var out = Data()
        var rest = data[...]
        repeat {
            let piece = rest.prefix(65535)
            rest = rest.dropFirst(piece.count)
            let n = UInt16(piece.count)
            out.append(rest.isEmpty ? 1 : 0)
            out.append(contentsOf: [UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8(~n >> 8)])
            out.append(piece)
        } while !rest.isEmpty
        return out
    }

    func data() -> Data {
        func u16(_ v: Int, _ d: inout Data) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        var out = Data(), central = Data()
        for e in entries {
            let body = e.deflate ? (e.raw ?? Self.storedDeflate(e.data)) : e.data
            let method = e.deflate ? 8 : 0
            let crc = CRC32.checksum(e.data)
            let offset = out.count
            u32(0x0403_4b50, &out); u16(20, &out); u16(0, &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(body.count), &out); u32(UInt32(e.data.count), &out); u16(e.name.utf8.count, &out); u16(0, &out)
            out.append(contentsOf: Array(e.name.utf8)); out.append(body)
            u32(0x0201_4b50, &central); u16(0x031E, &central); u16(20, &central); u16(0, &central); u16(method, &central); u16(0, &central); u16(0, &central)
            u32(crc, &central); u32(UInt32(body.count), &central); u32(UInt32(e.data.count), &central); u16(e.name.utf8.count, &central)
            u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(UInt32(e.link ? 0o120777 : 0o100644) << 16, &central); u32(UInt32(offset), &central)
            central.append(contentsOf: Array(e.name.utf8))
        }
        let cdOffset = out.count
        out.append(central)
        u32(0x0605_4b50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(central.count), &out); u32(UInt32(cdOffset), &out); u16(0, &out)
        return out
    }
}
