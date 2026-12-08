import Foundation
import Testing
@testable import XlessCore

/// The start of wsl.exe for a build in xless's distribution, as data: nothing of it comes from this process's environment.
@Suite struct WSLLaunchTests {
    @Test func theLaunchIsMadeFromNothing() throws {
        let launch = try WSLLaunch.build(project: "/home/xless/App", extra: ["--build-number", "7"], systemDirectory: #"C:\Windows\system32"#, windowsDirectory: #"C:\Windows"#)
        #expect(launch.executable == #"C:\Windows\system32\wsl.exe"#)
        #expect(launch.arguments == ["--distribution", "xless", "--user", "xless", "--cd", "/", "--exec", "/opt/xless/bin/xless", "run", "--started-by-windows",
                                     "/home/xless/App", "--to", "finalize", "--build-number", "7"])
        #expect(launch.environment == [#"SystemRoot=C:\Windows"#])
        #expect(launch.commandLine.hasPrefix(#""C:\Windows\system32\wsl.exe" --distribution xless --user xless"#))
        #expect(launch.commandLine == WindowsCommandLine.line([launch.executable] + launch.arguments))
        let spaced = try WSLLaunch.build(project: "/home/xless/My App", extra: [], systemDirectory: #"D:\Win dows\System32\"#, windowsDirectory: #"D:\Win dows"#)
        #expect(spaced.executable == #"D:\Win dows\System32\wsl.exe"# && spaced.commandLine.hasSuffix(#" "/home/xless/My App" --to finalize"#))
    }

    @Test func noArgumentBecomesAnOptionOfWSL() {
        for bad in ["\"a b\" --user root", "a\u{1}b", "", "a\nb", "a\u{0}b", "a\u{7F}", "a\u{85}b", #"a\""#] {
            #expect(throws: XlessError.self, "\(bad)") { try WSLLaunch.build(project: "/home/xless/App", extra: [bad], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
            #expect(throws: XlessError.self, "\(bad)") { try WSLLaunch.build(project: bad.isEmpty ? "" : "/home/xless/" + bad, extra: [], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
        }
        #expect(throws: XlessError.self) { try WSLLaunch.build(project: "home/xless/App", extra: [], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
        #expect(throws: XlessError.self) { try WSLLaunch.build(project: "/a", extra: [String(repeating: "x", count: 33_000)], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
        for directory in ["system32", #"\\server\s"#, #"C:"#, "C:/W", #"C:\W"s"#, "C:\\W\u{1}", #"\\?\C:\W"#, "1:\\W"] {
            #expect(throws: XlessError.self, "\(directory)") { try WSLLaunch.build(project: "/a", extra: [], systemDirectory: directory, windowsDirectory: #"C:\W"#) }
            #expect(throws: XlessError.self, "\(directory)") { try WSLLaunch.build(project: "/a", extra: [], systemDirectory: #"C:\W\s"#, windowsDirectory: directory) }
        }
        // the longest line that Windows takes, and one more
        let head = WindowsCommandLine.line([#"C:\W\s\wsl.exe"#] + (try! WSLLaunch.build(project: "/a", extra: [], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#)).arguments).utf16.count
        let fits = String(repeating: "x", count: 32_766 - head - 1)
        #expect(throws: Never.self) { try WSLLaunch.build(project: "/a", extra: [fits], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
        #expect(throws: XlessError.self) { try WSLLaunch.build(project: "/a", extra: [fits + "x"], systemDirectory: #"C:\W\s"#, windowsDirectory: #"C:\W"#) }
    }

    #if os(Windows)
    /// The program is the system's System32, not what a variable says.
    @Test func theLaunchHereIsTheSystemsWSL() throws {
        let old = ProcessInfo.processInfo.environment["SystemRoot"]
        WindowsProcess.setEnvironment("SystemRoot", #"D:\Elsewhere"#)
        defer { WindowsProcess.setEnvironment("SystemRoot", old ?? "") }
        let launch = try WSLLaunch.build(project: "/home/xless/App", extra: [])
        #expect(launch.executable.lowercased().hasSuffix(#"\system32\wsl.exe"#) && !launch.executable.hasPrefix(#"D:\Elsewhere"#))
        #expect(launch.environment.count == 1 && launch.environment[0].hasPrefix("SystemRoot=") && !launch.environment[0].contains("Elsewhere"))
    }
    #endif
}
