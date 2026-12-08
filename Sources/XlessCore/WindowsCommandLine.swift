/// Arguments as Windows hands them to a program: one command line, which the program splits again (CommandLineToArgvW, and the C
/// runtime, by the same rule), and an environment block.
public enum WindowsCommandLine {
    /// One argument, as it is split back out of a command line: as it is where nothing in it splits it, else in `"`, with `\` doubled
    /// where a `"` follows it and each `"` written `\"`.
    public static func quoted(_ argument: String) -> String {
        if !argument.isEmpty, !argument.unicodeScalars.contains(where: { " \t\n\u{0B}\"".unicodeScalars.contains($0) }) { return argument }
        var out = "\"", slashes = 0
        for scalar in argument.unicodeScalars {
            switch scalar {
            case "\\": slashes += 1
            case "\"":
                out += String(repeating: "\\", count: slashes * 2 + 1) + "\""
                slashes = 0
            default:
                out += String(repeating: "\\", count: slashes)
                out.unicodeScalars.append(scalar)
                slashes = 0
            }
        }
        return out + String(repeating: "\\", count: slashes * 2) + "\""
    }

    /// The command line of `argv`: the program in `"` (its own rule has no escapes, so it can have no `"`), each argument `quoted`.
    public static func line(_ argv: [String]) -> String {
        precondition(!argv.isEmpty && !argv[0].contains("\""), "a program's path has no \"")
        return (["\"\(argv[0])\""] + argv.dropFirst().map(quoted)).joined(separator: " ")
    }

    /// `NAME=value` entries as CreateProcessW takes them: sorted by name without case (Windows' rule: by code unit, letters upper-cased),
    /// each in UTF-16 and ended by a NUL, and a NUL after the last.
    public static func environmentBlock(_ entries: [String]) -> [UInt16] {
        func upper(_ units: some Sequence<UInt16>) -> [UInt16] { units.map { (0x61...0x7A).contains($0) ? $0 - 32 : $0 } }
        func name(_ entry: String) -> [UInt16] {
            // (a name may start with `=`, as `=C:` does)
            let units = Array(entry.utf16)
            let end = units.dropFirst().firstIndex(of: 0x3D) ?? units.endIndex
            return upper(units[..<end])
        }
        let sorted = entries.sorted { one, other in
            let (a, b) = (name(one), name(other))
            return a != b ? a.lexicographicallyPrecedes(b) : Array(one.utf16).lexicographicallyPrecedes(Array(other.utf16))
        }
        return sorted.flatMap { Array($0.utf16) + [0] } + (sorted.isEmpty ? [0, 0] : [0])
    }
}
