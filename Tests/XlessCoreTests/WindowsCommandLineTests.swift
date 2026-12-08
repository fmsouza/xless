import Testing
@testable import XlessCore
#if os(Windows)
import CXlessWindowsTestSupport
#endif

/// An argv as one Windows command line, by the rule that CommandLineToArgvW (and the C runtime) undo.
@Suite struct WindowsCommandLineTests {
    @Test func anArgumentIsQuotedOnlyWhereItMustBe() {
        #expect(WindowsCommandLine.quoted("abc") == "abc")
        #expect(WindowsCommandLine.quoted("") == "\"\"")
        #expect(WindowsCommandLine.quoted("a b") == "\"a b\"")
        #expect(WindowsCommandLine.quoted(#"a\"b"#) == #""a\\\"b""#)
        #expect(WindowsCommandLine.quoted(#"a b\"#) == #""a b\\""#)
        #expect(WindowsCommandLine.quoted(#"C:\x\y"#) == #"C:\x\y"#)
        #expect(WindowsCommandLine.quoted(#"a\\"#) == #"a\\"#)
        #expect(WindowsCommandLine.quoted("a\tb") == "\"a\tb\"")
        #expect(WindowsCommandLine.quoted("\"") == #""\"""#)
        #expect(WindowsCommandLine.quoted(#"\\"\\"#) == #""\\\\\"\\\\""#)
    }

    @Test func theProgramIsQuotedAlways() {
        #expect(WindowsCommandLine.line([#"C:\W\s\wsl.exe"#, "a b", "c"]) == #""C:\W\s\wsl.exe" "a b" c"#)
        #expect(WindowsCommandLine.line([#"C:\W\s\wsl.exe"#]) == #""C:\W\s\wsl.exe""#)
    }

    @Test func theEnvironmentBlockIsSortedAndEnds() {
        #expect(WindowsCommandLine.environmentBlock(["b=2", "A=1"]) == Array("A=1".utf16) + [0] + Array("b=2".utf16) + [0, 0])
        #expect(WindowsCommandLine.environmentBlock(["SystemRoot=C:\\Windows"]) == Array("SystemRoot=C:\\Windows".utf16) + [0, 0])
        // by name, letters upper-cased: `AB` before `A_B` (B is 0x42, _ 0x5F)
        #expect(WindowsCommandLine.environmentBlock(["A_B=2", "ab=1", "a=3"]) == Array("a=3".utf16) + [0] + Array("ab=1".utf16) + [0] + Array("A_B=2".utf16) + [0, 0])
        #expect(WindowsCommandLine.environmentBlock([]) == [0, 0])
    }

    #if os(Windows)
    /// What Windows itself makes of the line: every argument comes back as it was, one for one.
    @Test func windowsSplitsTheLineBackIntoTheArguments() throws {
        let argv = [#"C:\Windows\system32\wsl.exe"#, "a b", #"a\\"#, #"a\"b"#, #"a b\\"#, "--user root", "", "\t", "é ü", #"\"#, #"\\"\\"#, "x"]
        #expect(try split(WindowsCommandLine.line(argv)) == argv)
    }

    private func split(_ line: String) throws -> [String] {
        var out = [UInt16](repeating: 0, count: 65536)
        let count = line.withCString(encodedAs: UTF16.self) { xless_test_split_command_line($0, &out, out.count) }
        try #require(count > 0)
        return out.split(separator: 0, omittingEmptySubsequences: false).prefix(Int(count)).map { String(decoding: $0, as: UTF16.self) }
    }
    #endif
}
