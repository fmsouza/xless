import Foundation

/// A project's Windows path, as the Windows xless is given it, and the path of the same directory in xless's own WSL distribution
/// (#200). Only a path in that distribution is taken: a project on a Windows drive or share has one mode for all its files, and builds
/// there are slow.
public enum WSLProjectPath {
    /// `\\wsl.localhost\xless\home\xless\App` (or `\\wsl$\…`, `\\?\UNC\wsl.localhost\…`, `//wsl.localhost/…`) → `/home/xless/App`.
    public static func linux(_ windowsPath: String) throws(XlessError) -> String {
        let units = Array(windowsPath.utf16)
        func isSeparator(_ unit: UInt16, verbatim: Bool) -> Bool { unit == 0x5C || (!verbatim && unit == 0x2F) }
        let verbatimUNC = Array(#"\\?\UNC\"#.utf16)
        let rest: ArraySlice<UInt16>, verbatim: Bool
        if units.count >= verbatimUNC.count, folded(units.prefix(verbatimUNC.count)) == folded(verbatimUNC[...]) {
            rest = units.dropFirst(verbatimUNC.count)
            verbatim = true
        } else if units.count > 2, isSeparator(units[0], verbatim: false), isSeparator(units[1], verbatim: false),
                  !isSeparator(units[2], verbatim: false) {
            rest = units.dropFirst(2)
            verbatim = false
        } else {
            throw elsewhere(windowsPath) // a drive, a device, `\\?\C:\…`, a relative path
        }
        var parts = rest.split(omittingEmptySubsequences: false) { isSeparator($0, verbatim: verbatim) }.map { String(decoding: $0, as: UTF16.self) }
        if parts.count > 2, parts.last == "" { parts.removeLast() } // a trailing separator
        guard parts.count >= 2, ["wsl.localhost", "wsl$"].contains(lower(parts[0])) else { throw elsewhere(windowsPath) }
        guard lower(parts[1]) == WSLDistribution.name else {
            throw XlessError(.config, "\(TerminalText.escaped(windowsPath)) is in the WSL distribution \(TerminalText.escaped(parts[1])), not in xless's own (\(WSLDistribution.name))", fix: fix)
        }
        let inside = parts.dropFirst(2)
        guard !inside.isEmpty else {
            throw XlessError(.config, "\(TerminalText.escaped(windowsPath)) is the whole distribution: the project is a directory in it", fix: fix)
        }
        for part in inside {
            if let problem = problem(part, verbatim: verbatim) { throw XlessError(.config, "\(TerminalText.escaped(windowsPath)) \(problem)", fix: fix) }
        }
        return "/" + inside.joined(separator: "/")
    }

    private static let fix = #"put the project in xless's WSL distribution, as \\wsl.localhost\xless\home\xless\<project>, and give that path"#

    private static func elsewhere(_ path: String) -> XlessError {
        XlessError(.config, "\(TerminalText.escaped(path)) is on a Windows drive or share: its files there have one mode for everybody, and a build there is slow", fix: fix)
    }

    /// Why one name of the path is not taken as a name in the distribution, or nil.
    private static func problem(_ part: String, verbatim: Bool) -> String? {
        if part.isEmpty { return "has an empty name in it (two separators)" }
        if part == "." || part == ".." { return "has \(part) in it: give the directory's own path" }
        for scalar in part.unicodeScalars {
            if TerminalText.isControl(scalar) { return "has a control character in it" }
            // What Windows shows for a Linux name's `:`, `*`, `?`, …: the name in the distribution is another one.
            if (0xF000...0xF0FF).contains(scalar.value) { return "has a character in it that stands for another one in the distribution" }
            if #"<>:"|?*"#.unicodeScalars.contains(scalar) || (verbatim && scalar == "/") { return "has a \(scalar) in a name" }
        }
        // Windows drops these at a name's end, outside `\\?\`: the name in the distribution would be another one.
        if let last = part.unicodeScalars.last, last == "." || last == " " { return "has a name that ends in a dot or a space" }
        return nil
    }

    private static func folded(_ units: ArraySlice<UInt16>) -> [UInt16] { units.map { (0x61...0x7A).contains($0) ? $0 - 32 : $0 } }

    private static func lower(_ text: String) -> String { String(decoding: text.utf8.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }, as: UTF8.self) }
}
