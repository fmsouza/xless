import Foundation

/// The text of a distribution's `/etc/wsl.conf`, read strictly: what WSL takes for certain is taken, the rest is not. Fails safe:
/// what cannot be read so says nothing, so a setting it would turn off is not off.
public struct WSLConf: Equatable, Sendable {
    /// No line goes on in the next one (a `\` at its end, which WSL's reading of is not known).
    public let isReadable: Bool
    /// (section, key, value) as said, in order; section and key in ASCII lower case, the section with its brackets.
    private let said: [Said]

    private struct Said: Equatable, Sendable {
        let section: String, key: String, value: String
    }

    public init(_ text: String) {
        var section = "", said: [Said] = [], readable = true
        // Lines end at LF or CR, nothing else (U+2028 is no end, a BOM no space): a line WSL may read otherwise says nothing here.
        for line in text.utf8.split(whereSeparator: { [UInt8(ascii: "\n"), UInt8(ascii: "\r")].contains($0) }) {
            let line = Self.trimmed(String(decoding: line.prefix { $0 != UInt8(ascii: "#") }, as: UTF8.self))
            if line.hasSuffix("\\") { readable = false; break } // it goes on in the next one
            if line.hasPrefix("[") { section = Self.lower(line); continue }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(Self.trimmed)
            if parts.count == 2 { said.append(Said(section: section, key: Self.lower(parts[0]), value: parts[1])) }
        }
        isReadable = readable
        self.said = readable ? said : []
    }

    /// Every value said for `key` in `[section]`, as written (comments and surrounding blanks trimmed, `"` kept). Empty where the
    /// text cannot be read.
    public func values(_ section: String, _ key: String) -> [String] {
        let section = "[\(Self.lower(section))]", key = Self.lower(key)
        return said.filter { $0.section == section && $0.key == key }.map(\.value)
    }

    /// Said at least once, and every time as false (`false`, `0`, `"false"`, `"0"`, in any case).
    public func isFalse(_ section: String, _ key: String) -> Bool { every(section, key, in: ["false", "0", "\"false\"", "\"0\""]) }

    /// Said at least once, and every time as true (`true`, `1`, `"true"`, `"1"`, in any case).
    public func isTrue(_ section: String, _ key: String) -> Bool { every(section, key, in: ["true", "1", "\"true\"", "\"1\""]) }

    private func every(_ section: String, _ key: String, in words: Set<String>) -> Bool {
        let values = values(section, key)
        return !values.isEmpty && values.allSatisfy { words.contains(Self.lower($0)) }
    }

    private static func trimmed(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }

    /// ASCII letters only: a Kelvin sign is no `k` here, nor `İ` an `i`.
    private static func lower(_ text: String) -> String {
        String(decoding: text.utf8.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }
}
