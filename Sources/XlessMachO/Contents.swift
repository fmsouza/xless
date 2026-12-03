import Foundation

/// What `xless release check` reads of an image: the symbols it imports and defines, the C strings of some of its
/// sections, and the entitlements its code signature carries. Bounds-checked; nothing is written.
extension MachO {
    static let nStab: UInt8 = 0xe0
    static let nType: UInt8 = 0x0e
    static let nExt: UInt8 = 0x01
    static let nUndf: UInt8 = 0x0

    /// The external symbols of every slice: those it imports (undefined) and those it defines. Debugging (stab) entries
    /// and local symbols are left out. An image without a symbol table has none.
    public static func symbols(in data: Data) throws -> (imported: Set<String>, defined: Set<String>) {
        var imported: Set<String> = [], defined: Set<String> = []
        for r in try slices(data) {
            var symtab: (off: Int, n: Int, str: Int, strsize: Int)?
            try forEachLoadCommand(data, slice: r) { off, cmd, size in
                guard cmd == lcSymtab else { return }
                guard size >= 24 else { throw MachOError.truncated }
                symtab = (Int(try data.u32(off + 8)), Int(try data.u32(off + 12)), Int(try data.u32(off + 16)), Int(try data.u32(off + 20)))
            }
            guard let st = symtab else { continue }
            let base = r.lowerBound
            guard st.n <= (r.count / 16), base + st.off + st.n * 16 <= r.upperBound, base + st.str + st.strsize <= r.upperBound else {
                throw MachOError.truncated
            }
            let strings = base + st.str
            for i in 0..<st.n {
                let e = base + st.off + i * 16
                let type = data[data.startIndex + e + 4]
                guard type & nStab == 0, type & nExt != 0 else { continue }
                let strx = Int(try data.u32(e))
                guard strx < st.strsize else { throw MachOError.truncated }
                let start = data.startIndex + strings + strx, end = data.startIndex + strings + st.strsize
                let name = String(decoding: data[start..<(data[start..<end].firstIndex(of: 0) ?? end)], as: UTF8.self)
                if type & nType == nUndf { imported.insert(name) } else { defined.insert(name) }
            }
        }
        return (imported, defined)
    }

    /// The C strings (NUL-terminated, empty ones left out) of the sections named `sections` (`__cstring`,
    /// `__objc_classname`…) of the first slice, in file order.
    public static func cStrings(in data: Data, sections: Set<String>) throws -> [String] {
        guard let r = try slices(data).first else { return [] }
        var out: [String] = []
        try forEachLoadCommand(data, slice: r) { off, cmd, size in
            guard cmd == lcSegment64 else { return }
            guard size >= 72 else { throw MachOError.truncated }
            let count = Int(try data.u32(off + 64))
            guard 72 + count * 80 <= size else { throw MachOError.truncated }
            for i in 0..<count {
                let s = off + 72 + i * 80
                let nameBytes = data[(data.startIndex + s)..<(data.startIndex + s + 16)].prefix { $0 != 0 }
                guard sections.contains(String(decoding: nameBytes, as: UTF8.self)) else { continue }
                let length = Int(try data.u64(s + 40)), offset = Int(try data.u32(s + 48))
                guard length >= 0, r.lowerBound + offset + length <= r.upperBound else { throw MachOError.truncated }
                let start = data.startIndex + r.lowerBound + offset
                for piece in data[start..<(start + length)].split(separator: 0) {
                    out.append(String(decoding: piece, as: UTF8.self))
                }
            }
        }
        return out
    }

    static let csMagicEmbeddedSignature: UInt32 = 0xfade0cc0
    static let csMagicEmbeddedEntitlements: UInt32 = 0xfade7171
    static let csSlotEntitlements: UInt32 = 5

    /// The entitlements (an XML property list) the code signature of the first slice carries; nil when the image is not
    /// signed or its signature has no entitlements.
    public static func signedEntitlements(in data: Data) throws -> Data? {
        guard let r = try slices(data).first else { return nil }
        var signature: (off: Int, size: Int)?
        try forEachLoadCommand(data, slice: r) { off, cmd, size in
            guard cmd == lcCodeSignature else { return }
            guard size >= 16 else { throw MachOError.truncated }
            signature = (Int(try data.u32(off + 8)), Int(try data.u32(off + 12)))
        }
        guard let sig = signature else { return nil }
        let base = r.lowerBound + sig.off
        guard sig.size >= 12, base + sig.size <= r.upperBound else { throw MachOError.truncated }
        guard try data.u32(base, bigEndian: true) == csMagicEmbeddedSignature else { throw MachOError.unsupported("code signature") }
        let count = Int(try data.u32(base + 8, bigEndian: true))
        guard 12 + count * 8 <= sig.size else { throw MachOError.truncated }
        for i in 0..<count {
            guard try data.u32(base + 12 + i * 8, bigEndian: true) == csSlotEntitlements else { continue }
            let blob = Int(try data.u32(base + 16 + i * 8, bigEndian: true))
            guard blob + 8 <= sig.size, try data.u32(base + blob, bigEndian: true) == csMagicEmbeddedEntitlements else { throw MachOError.truncated }
            let length = Int(try data.u32(base + blob + 4, bigEndian: true))
            guard length >= 8, blob + length <= sig.size else { throw MachOError.truncated }
            let start = data.startIndex + base + blob + 8
            return Data(data[start..<(start + length - 8)])
        }
        return nil
    }
}
