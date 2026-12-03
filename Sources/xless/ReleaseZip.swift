import Foundation
import XlessASC
import XlessCore

/// The Windows package of a release (`xless-<version>-windows-x86_64.zip`, scripts/windows-package.py): unpacked as
/// scripts/install.ps1 unpacks it. Every entry is a file below `<top>/` whose name is made of plain characters (no `..`, no
/// directory entry, no link, no name twice), stored or deflated, its CRC-32 and size checked; at most `limit` bytes in all.
/// Deflate is `GzipDecoder`'s (no zlib): each entry is handed to it as a gzip member made of the entry's own data, CRC-32 and size.
enum ReleaseZip {
    static func extract(_ zip: URL, top: String, into directory: URL, limit: Int = ReleaseDownload.largest) throws {
        let bytes = [UInt8](try Data(contentsOf: zip))
        func bad(_ why: String) -> XlessError {
            XlessError(.upgrade, "\(zip.lastPathComponent) is not a zip of a release: \(why)", fix: "nothing was changed; report it (https://github.com/fmsouza/xless/issues)")
        }
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= bytes.count else { throw bad("it ends too soon") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            let low = try u16(at), high = try u16(at + 2)
            return low | high << 16
        }

        // The end of the central directory: its signature, at most 64 KiB of comment from the end.
        var end = -1
        var at = bytes.count - 22
        while at >= max(0, bytes.count - 22 - 65535) {
            if try u32(at) == 0x0605_4B50 { end = at; break }
            at -= 1
        }
        guard end >= 0 else { throw bad("no central directory") }
        let count = try u16(end + 10), size = try u32(end + 12), start = try u32(end + 16)
        guard count != 0xFFFF, size != 0xFFFF_FFFF, start != 0xFFFF_FFFF, start + size <= end else { throw bad("its central directory is not where it says") }

        var seen = Set<String>()
        var left = limit
        var entry = start
        for _ in 0..<count {
            guard try u32(entry) == 0x0201_4B50 else { throw bad("an entry of its central directory is not one") }
            let flags = try u16(entry + 8), method = try u16(entry + 10)
            let crc = UInt32(try u32(entry + 16)), packed = try u32(entry + 20), unpacked = try u32(entry + 24)
            let nameLength = try u16(entry + 28), extraLength = try u16(entry + 30), commentLength = try u16(entry + 32)
            let local = try u32(entry + 42)
            guard entry + 46 + nameLength <= bytes.count, let full = String(bytes: bytes[(entry + 46)..<(entry + 46 + nameLength)], encoding: .utf8) else {
                throw bad("an entry has no name")
            }
            entry += 46 + nameLength + extraLength + commentLength
            let inside = full.hasPrefix(top + "/") ? String(full.dropFirst(top.count + 1)) : ""
            guard inside.wholeMatch(of: /([A-Za-z0-9_+-][A-Za-z0-9._+-]*\/)*[A-Za-z0-9_+-][A-Za-z0-9._+-]*/) != nil,
                  full.firstMatch(of: /\.(\/|$)/) == nil, seen.insert(full.lowercased()).inserted else {
                throw bad("it has an entry that no release has: '\(TerminalText.escaped(full))'")
            }
            guard flags & 1 == 0, method == 0 || method == 8 else { throw bad("\(full) is encrypted, or compressed in a way that no release is") }
            guard unpacked <= left else { throw bad("it holds more than a release does") }
            left -= unpacked

            guard try u32(local) == 0x0403_4B50 else { throw bad("\(full) is not where its central directory says") }
            let nameSize = try u16(local + 26), extraSize = try u16(local + 28)
            let data = local + 30 + nameSize + extraSize
            guard data + packed <= start else { throw bad("\(full) runs past its end") }
            let raw = bytes[data..<(data + packed)]

            let path = directory.appendingPathComponent(inside)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: path.path), FileManager.default.createFile(atPath: path.path, contents: nil) else {
                throw XlessError(.upgrade, "cannot write \(path.path)", fix: "check the disk's free space; nothing was changed")
            }
            let out = try FileHandle(forWritingTo: path)
            defer { try? out.close() }
            if method == 0 {
                let content = Data(raw)
                guard packed == unpacked, CRC32.checksum(content) == crc else { throw bad("\(full) is corrupt") }
                try out.write(contentsOf: content)
            } else {
                var decoder = GzipDecoder { try out.write(contentsOf: $0) }
                // A gzip member: its header (deflate, no name, no time), the entry's deflate data, its CRC-32 and size.
                var member: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF]
                member += raw
                for value in [UInt32(crc), UInt32(truncatingIfNeeded: unpacked)] {
                    member += [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)]
                }
                do {
                    try decoder.write(Data(member))
                    try decoder.finish()
                } catch let error as GzipError {
                    throw bad("\(full) is corrupt (\(error.description))")
                }
                guard decoder.bytesOut == unpacked else { throw bad("\(full) is corrupt") }
            }
        }
    }
}

/// A directory's files replaced by another's, file by file, as install.ps1 does where a file is in use: Windows renames a
/// running program and the libraries it has loaded, while it deletes neither. Every file of `root` (but the names starting with
/// `.xless-`, where the upgrade's own directories are) goes to `old`, then every file of `new` into `root`. Any failure puts
/// back what was moved, so that the previous xless is there as it was.
enum TreeSwap {
    static let reserved = ".xless-"

    /// The files below `directory`, as relative paths with `/`; a link is refused (no xless puts one there).
    static func files(in directory: URL, skippingReserved: Bool) throws -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        func walk(_ dir: URL, _ below: String) throws {
            for name in try fm.contentsOfDirectory(atPath: dir.path).sorted() {
                if below.isEmpty, skippingReserved, name.hasPrefix(reserved) { continue }
                let path = dir.appendingPathComponent(name)
                let attributes = try fm.attributesOfItem(atPath: path.path)
                if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                    throw XlessError(.upgrade, "\(path.path) is a link, which no xless put there", fix: "remove it, or install xless with the install line")
                }
                if attributes[.type] as? FileAttributeType == .typeDirectory { try walk(path, below + name + "/") } else { found.append(below + name) }
            }
        }
        try walk(directory, "")
        return found
    }

    static func replace(_ root: URL, with new: URL, keepingOldIn old: URL,
                        move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws {
        let fm = FileManager.default
        let previous = try files(in: root, skippingReserved: true)
        let next = try files(in: new, skippingReserved: false)
        func place(_ base: URL, _ name: String) -> URL { base.appendingPathComponent(name) }
        func into(_ from: URL, _ to: URL) throws {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try move(from, to)
        }
        var movedOut: [String] = [], movedIn: [String] = []
        do {
            for name in previous { try into(place(root, name), place(old, name)); movedOut.append(name) }
            for name in next { try into(place(new, name), place(root, name)); movedIn.append(name) }
        } catch {
            for name in movedIn.reversed() {
                do { try into(place(root, name), place(new, name)) } catch { try? fm.removeItem(at: place(root, name)) }
            }
            for name in movedOut.reversed() { try? into(place(old, name), place(root, name)) }
            throw XlessError(.upgrade, "cannot replace the files of \(root.path): \(error.localizedDescription)",
                             fix: "the previous xless was put back; end the other xless that runs, and run xless upgrade again")
        }
        removeEmpty(root, top: true)
    }

    /// Directories that the swap emptied (an older release's that the new one has not).
    private static func removeEmpty(_ dir: URL, top: Bool) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where !(top && name.hasPrefix(reserved)) {
            let path = dir.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: path.path, isDirectory: &isDirectory), isDirectory.boolValue {
                removeEmpty(path, top: false)
                if (try? fm.contentsOfDirectory(atPath: path.path))?.isEmpty == true { try? fm.removeItem(at: path) }
            }
        }
    }

    /// What earlier upgrades left in `root`: the previous files (deleted once nothing runs them: the next start), and an upgrade's
    /// download that was cut more than a day ago.
    static func removeLeftovers(in root: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix(reserved) {
            let path = root.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date ?? now
            if name.hasPrefix("\(reserved)old.") || (name.hasPrefix("\(reserved)new.") && now.timeIntervalSince(modified) > 86400) {
                try? fm.removeItem(at: path)
            }
        }
    }
}
