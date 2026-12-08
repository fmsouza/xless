import Foundation
#if os(Windows)
import CXlessWindows
#endif

/// How the Windows xless starts a build in its own WSL distribution (#200), as data: wsl.exe by its absolute path in Windows' own
/// System32, arguments that wsl.exe cannot take for options of its own, and an environment made from nothing. Nothing starts it yet.
public struct WSLLaunch: Equatable, Sendable {
    /// The program, by its whole path.
    public let executable: String
    /// What follows the program.
    public let arguments: [String]
    /// The two as one Windows command line.
    public let commandLine: String
    /// The whole environment: `SystemRoot`, which Windows' own libraries need, and nothing of this process's (no `WSLENV`, no `PATH`).
    public let environment: [String]

    /// The longest command line that CreateProcessW takes, its NUL counted.
    static let longest = 32_767

    /// - Parameters:
    ///   - project: the project's path in the distribution (`WSLProjectPath.linux`).
    ///   - extra: more arguments for `xless run`.
    ///   - systemDirectory: Windows' System32 (`GetSystemDirectoryW`), `windowsDirectory` Windows' own (`GetSystemWindowsDirectoryW`).
    public static func build(project: String, extra: [String], systemDirectory: String, windowsDirectory: String) throws(XlessError) -> WSLLaunch {
        for directory in [systemDirectory, windowsDirectory] where !isDriveDirectory(directory) {
            throw XlessError(.config, "\(TerminalText.escaped(directory)) is not a directory on a drive (X:\\…)", fix: "this is a bug of xless: report it")
        }
        guard project.hasPrefix("/") else {
            throw XlessError(.config, "\(TerminalText.escaped(project)) is not a path in the distribution", fix: #"give the project's path as \\wsl.localhost\xless\…"#)
        }
        // wsl.exe reads its own command line before it hands what follows --exec on: how is not settled (docs/research/wsl-builds.md#wsl-exec-arguments),
        // so nothing goes there that its reading or the C runtime's could take otherwise.
        for argument in [project] + extra {
            if argument.isEmpty || argument.unicodeScalars.contains(where: { $0 == "\"" || TerminalText.isControl($0) }) {
                throw XlessError(.config, "the argument \"\(TerminalText.escaped(argument))\" cannot be handed to the build in WSL: it is empty, or has a \" or a control character in it",
                                 fix: "leave it out, or give it without them")
            }
        }
        let executable = (systemDirectory.hasSuffix("\\") ? String(systemDirectory.dropLast()) : systemDirectory) + "\\wsl.exe"
        let arguments = ["--distribution", WSLDistribution.name, "--user", WSLDistribution.user, "--cd", "/", "--exec", WSLDistribution.xless,
                         "run", "--started-by-windows", project, "--to", "finalize"] + extra
        let line = WindowsCommandLine.line([executable] + arguments)
        guard line.utf16.count < longest else {
            throw XlessError(.config, "the command line for the build in WSL is \(line.utf16.count) characters long, Windows takes \(longest - 1)", fix: "give fewer or shorter arguments")
        }
        let windows = windowsDirectory.hasSuffix("\\") ? String(windowsDirectory.dropLast()) : windowsDirectory
        return WSLLaunch(executable: executable, arguments: arguments, commandLine: line, environment: ["SystemRoot=\(windows)"])
    }

    /// `X:\…`: a whole path on a drive, which a variable or a relative path cannot change; no `"` (it is quoted in the command line) and
    /// no control character.
    static func isDriveDirectory(_ path: String) -> Bool {
        let scalars = Array(path.unicodeScalars)
        guard scalars.count >= 3, scalars[0].isASCII, ("A"..."Z").contains(Character(scalars[0])) || ("a"..."z").contains(Character(scalars[0])),
              scalars[1] == ":", scalars[2] == "\\" else { return false }
        return !scalars.contains { $0 == "\"" || $0 == "/" || TerminalText.isControl($0) }
    }

    #if os(Windows)
    /// The same, with System32 and Windows' directory as the system has them (not as `SystemRoot` or `PATH` say).
    public static func build(project: String, extra: [String]) throws(XlessError) -> WSLLaunch {
        var system = [UInt16](repeating: 0, count: 32768), windows = [UInt16](repeating: 0, count: 32768)
        guard xless_system_directory(&system, system.count) > 0, xless_windows_directory(&windows, windows.count) > 0 else {
            throw XlessError(.config, "Windows does not say where its System32 is", fix: "run xless again; if it says so again, report it")
        }
        return try build(project: project, extra: extra, systemDirectory: String(wide: system), windowsDirectory: String(wide: windows))
    }
    #endif
}
