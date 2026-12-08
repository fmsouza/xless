import Testing
@testable import XlessCore

/// A project's Windows path, and its path in xless's distribution.
@Suite struct WSLProjectPathTests {
    @Test func aProjectInXlessDistributionHasItsLinuxPath() throws {
        for spelled in [#"\\wsl.localhost\xless\home\xless\App"#, #"\\WSL$\XLESS\home\xless\App\"#, #"\\?\UNC\wsl.localhost\xless\home\xless\App"#,
                        "//wsl.localhost/xless/home/xless/App", #"\\?\unc\WSL$\xless\home\xless\App\"#, #"\\wsl.localhost/xless\home/xless\App"#] {
            #expect(try WSLProjectPath.linux(spelled) == "/home/xless/App", "\(spelled)")
        }
        #expect(try WSLProjectPath.linux(#"\\wsl.localhost\xless\home\xless\My App\é"#) == "/home/xless/My App/é")
    }

    @Test func aProjectElsewhereIsRefused() {
        for path in [#"C:\src\App"#, "C:App", "C:/src/App", #"\\?\C:\src\App"#, #"\\.\C:\App"#, "//./C:/App", "//?/C:/App", #"\\server\share\App"#, #"\\wsl.localhost\Ubuntu\home\a\App"#,
                     #"src\App"#, "", #"\\wsl.localhost\xless"#, #"\\wsl.localhost\xless\"#, #"\\wsl.localhost"#, #"\\wsl.localhost\xless\home\..\root"#, #"\\wsl.localhost\xless\.\home"#,
                     #"\\wsl.localhost\xless\home\\a"#, #"\\wsl.localhost\xless\home\a\\"#, "\\\\wsl.localhost\\xless\\home\\a\u{F03A}b", #"\\wsl.localhost\xless\home\a"b"#,
                     #"\\?\UNC\wsl.localhost\xless\home/a"#, "\\\\wsl.localhost\\xless\\home\\a\u{1B}b", "\\\\wsl.localhost\\xless\\home\\a\u{0}b",
                     #"\\wsl.localhost\xless\home\a."#, #"\\wsl.localhost\xless\home\a "#, #"\\wsl.localhost\xless\home\a:b"#, #"\\wsl.localhost.\xless\home\a"#,
                     #"\\\wsl.localhost\xless\home\a"#, #"\\wsl.localhost\xless\home\a*"#] {
            #expect(throws: XlessError.self, "\(path)") { try WSLProjectPath.linux(path) }
        }
        let other = #expect(throws: XlessError.self) { try WSLProjectPath.linux(#"\\wsl.localhost\Ubuntu\a"#) }
        #expect(other?.cause.contains("Ubuntu") == true && other?.cause.contains("xless's own (xless)") == true && other?.stage == .config)
        #expect(other?.fix.contains(#"\\wsl.localhost\xless\home\xless\"#) == true)
        let drive = #expect(throws: XlessError.self) { try WSLProjectPath.linux(#"Z:\home\xless\App"#) } // a drive mapped to the distribution is still a drive
        #expect(drive?.cause.contains("one mode for everybody") == true && drive?.cause.contains("slow") == true)
        let shown = #expect(throws: XlessError.self) { try WSLProjectPath.linux("C:\\a\u{1B}[2J") }
        #expect(shown?.cause.unicodeScalars.contains("\u{1B}") == false)
    }
}
