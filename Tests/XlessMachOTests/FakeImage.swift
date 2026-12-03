import Foundation

/// A thin 64-bit Mach-O executable made up for a test: a `__TEXT` segment with the sections given (each a list of C
/// strings), a symbol table (undefined imports, defined externals), LC_LOAD_DYLIB commands, an LC_BUILD_VERSION and,
/// when `entitlements` is given, a code signature superblob holding them. Nothing in it comes from Apple.
struct FakeImage {
    var cpu: UInt32 = 0x0100000c
    var dylibs: [String] = []
    var imports: [String] = []
    var defines: [String] = []
    var sections: [(name: String, strings: [String])] = []
    var build: (platform: UInt32, minos: UInt32, sdk: UInt32)? = (2, 0x110000, 0x1a0000)
    var entitlements: Data?

    func data() -> Data {
        func u32(_ v: UInt32, _ d: inout Data) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u64(_ v: UInt64, _ d: inout Data) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func name16(_ s: String, _ d: inout Data) { var b = Array(s.utf8.prefix(16)); b += Array(repeating: 0, count: 16 - b.count); d.append(contentsOf: b) }
        func dylibSize(_ name: String) -> Int { (24 + name.utf8.count + 1 + 7) & ~7 }

        let segmentSize = 72 + 80 * sections.count
        var sizeofcmds = segmentSize + 24 + dylibs.map(dylibSize).reduce(0, +)
        if build != nil { sizeofcmds += 24 }
        if entitlements != nil { sizeofcmds += 16 }
        let ncmds = 2 + dylibs.count + (build != nil ? 1 : 0) + (entitlements != nil ? 1 : 0)

        // The payload after the load commands: section bytes, symbols, strings, signature.
        var payload = Data()
        let payloadStart = 32 + sizeofcmds
        var sectionPlaces: [(offset: Int, size: Int)] = []
        for s in sections {
            let bytes: [UInt8] = s.strings.flatMap { Array($0.utf8) + [0] }
            sectionPlaces.append((payloadStart + payload.count, bytes.count))
            payload.append(contentsOf: bytes)
        }
        while payload.count % 8 != 0 { payload.append(0) }
        var strtab = Data([0x20, 0])
        var symbols = Data()
        for (name, defined) in imports.map({ ($0, false) }) + defines.map({ ($0, true) }) {
            u32(UInt32(strtab.count), &symbols)
            symbols.append(defined ? 0x0f : 0x01)   // N_SECT|N_EXT, N_UNDF|N_EXT
            symbols.append(defined ? 1 : 0)
            symbols.append(contentsOf: [0, 0])
            u64(defined ? 0x1000 : 0, &symbols)
            strtab.append(contentsOf: Array(name.utf8) + [0])
        }
        let symoff = payloadStart + payload.count
        payload.append(symbols)
        let stroff = payloadStart + payload.count
        payload.append(strtab)
        while payload.count % 16 != 0 { payload.append(0) }
        var signature: (offset: Int, size: Int)?
        if let entitlements {
            func be(_ v: UInt32, _ d: inout Data) { var x = v.bigEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
            var blob = Data()
            be(0xfade7171, &blob); be(UInt32(8 + entitlements.count), &blob); blob.append(entitlements)
            var superblob = Data()
            be(0xfade0cc0, &superblob); be(UInt32(12 + 8 + blob.count), &superblob); be(1, &superblob)
            be(5, &superblob); be(20, &superblob)
            superblob.append(blob)
            signature = (payloadStart + payload.count, superblob.count)
            payload.append(superblob)
        }

        var cmds = Data()
        u32(0x19, &cmds); u32(UInt32(segmentSize), &cmds); name16("__TEXT", &cmds)
        u64(0, &cmds); u64(UInt64(payloadStart + payload.count), &cmds); u64(0, &cmds); u64(UInt64(payloadStart + payload.count), &cmds)
        u32(5, &cmds); u32(5, &cmds); u32(UInt32(sections.count), &cmds); u32(0, &cmds)
        for (s, place) in zip(sections, sectionPlaces) {
            name16(s.name, &cmds); name16("__TEXT", &cmds)
            u64(UInt64(place.offset), &cmds); u64(UInt64(place.size), &cmds)
            u32(UInt32(place.offset), &cmds); u32(0, &cmds); u32(0, &cmds); u32(0, &cmds); u32(0, &cmds); u32(0, &cmds); u32(0, &cmds); u32(0, &cmds)
        }
        u32(0x2, &cmds); u32(24, &cmds); u32(UInt32(symoff), &cmds); u32(UInt32(imports.count + defines.count), &cmds)
        u32(UInt32(stroff), &cmds); u32(UInt32(strtab.count), &cmds)
        for d in dylibs {
            let size = dylibSize(d)
            u32(0xc, &cmds); u32(UInt32(size), &cmds); u32(24, &cmds); u32(2, &cmds); u32(0x10000, &cmds); u32(0x10000, &cmds)
            cmds.append(contentsOf: Array(d.utf8)); cmds.append(Data(repeating: 0, count: size - 24 - d.utf8.count))
        }
        if let build {
            u32(0x32, &cmds); u32(24, &cmds); u32(build.platform, &cmds); u32(build.minos, &cmds); u32(build.sdk, &cmds); u32(0, &cmds)
        }
        if let signature {
            u32(0x1d, &cmds); u32(16, &cmds); u32(UInt32(signature.offset), &cmds); u32(UInt32(signature.size), &cmds)
        }
        precondition(cmds.count == sizeofcmds)

        var d = Data()
        u32(0xfeedfacf, &d); u32(cpu, &d); u32(0, &d); u32(2, &d)
        u32(UInt32(ncmds), &d); u32(UInt32(sizeofcmds), &d); u32(0, &d); u32(0, &d)
        return d + cmds + payload
    }
}
