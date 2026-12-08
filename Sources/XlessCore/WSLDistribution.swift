import Foundation

/// The facts of xless's own WSL 2 distribution, which builds started by the Windows xless run in (#200): its names, the
/// `/etc/wsl.conf` it must have, its registration on Windows, and the questions that keep it from signing.
public enum WSLDistribution {
    /// The distribution's name, as `wsl.exe --distribution` and `\\wsl.localhost\<name>` take it.
    public static let name = "xless"
    /// The user builds run as: no `sudo`, not root.
    public static let user = "xless"
    /// The Linux xless in it, under a prefix that only root may change.
    public static let xless = "/opt/xless/bin/xless"

    /// One line of `/etc/wsl.conf`.
    public struct Setting: Equatable, Sendable {
        public let section: String, key: String, value: String

        public init(_ section: String, _ key: String, _ value: String) {
            self.section = section
            self.key = key
            self.value = value
        }

        /// `[interop] enabled=false`, as a message names it.
        public var line: String { "[\(section)] \(key)=\(value)" }
    }

    /// What `/etc/wsl.conf` must say: no Windows program can be started, no Windows path is put in `PATH`, no drive is mounted (by
    /// WSL or by `/etc/fstab`), the GPU is not shared, and a session is the build user's.
    public static let settings: [Setting] = [
        Setting("interop", "enabled", "false"),
        Setting("interop", "appendWindowsPath", "false"),
        Setting("automount", "enabled", "false"),
        Setting("automount", "mountFsTab", "false"),
        Setting("gpu", "enabled", "false"),
        Setting("user", "default", user),
    ]

    /// The text of `/etc/wsl.conf` that makes the distribution so: `settings`, a section after the other, LF, no comments.
    public static var wslConf: String {
        var out = "", section = ""
        for setting in settings {
            if setting.section != section { out += "[\(setting.section)]\n"; section = setting.section }
            out += "\(setting.key)=\(setting.value)\n"
        }
        return out
    }

    /// The settings that `conf` does not make for certain: a boolean that is not false wherever it is said (or not said), a user that
    /// is not said exactly once as `xless`.
    public static func unmet(_ conf: WSLConf) -> [Setting] {
        settings.filter { setting in
            setting.value == "false" ? !conf.isFalse(setting.section, setting.key) : conf.values(setting.section, setting.key) != [setting.value]
        }
    }

    /// A fact not settled yet, which keeps a build started by Windows from signing.
    public struct Question: Equatable, Sendable {
        public let id: String, text: String
    }

    /// What must be settled, on Windows, before a build started by the Windows xless may sign: until then it builds and does not sign.
    /// Settling one is deleting it here, with the evidence in docs/research/wsl-builds.md.
    public static let unsettled: [Question] = [
        Question(id: "drives-over-vsock", text: "Whether a process without privileges can open the Windows drives' 9P share over vsock although no drive is mounted, and whether the filter that refuses vsock to the tools closes it (docs/research/wsl-builds.md#drives-over-vsock)"),
        Question(id: "crash-dump", text: "Whether a core limit of 1 byte keeps WSL from writing a crashed build process's dump to the Windows user's %TEMP% (docs/research/wsl-builds.md#crash-dump)"),
        Question(id: "tty-with-piped-stdin", text: "Whether build code can reach the terminal through /dev/tty while wsl.exe's standard input is a pipe (docs/research/wsl-builds.md#tty-with-piped-stdin)"),
        Question(id: "runners", text: "Which of GitHub's Windows runners have a WSL 2 that can be used, so that a test can run a build started by Windows (docs/research/wsl-builds.md#runners)"),
    ]

    /// Whether a build started by Windows may sign: only when nothing is left to settle.
    public static var maySign: Bool { unsettled.isEmpty }

    /// A distribution as Windows registers it (`HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss\{GUID}`, with the names WSL's
    /// source gives the values: `DistributionName`, `BasePath`, `Version`, `Flags`, `DefaultUid`). Reading them is not done yet (#200).
    public struct Registration: Equatable, Sendable {
        public var name: String, basePath: String, version: Int, flags: UInt32, defaultUid: UInt32

        public init(name: String, basePath: String, version: Int, flags: UInt32, defaultUid: UInt32) {
            self.name = name
            self.basePath = basePath
            self.version = version
            self.flags = flags
            self.defaultUid = defaultUid
        }
    }

    /// `WSL_DISTRIBUTION_FLAGS`: interop (1), Windows' `PATH` appended (2), drives mounted (4).
    static let flagsOn: UInt32 = 0x7

    /// Why `registration` is not xless's own distribution, one sentence each; empty: it is.
    /// - Parameter localAppData: the Windows user's `%LOCALAPPDATA%`, under whose `xless\wsl` xless keeps its distribution.
    public static func problems(_ registration: Registration, localAppData: String) -> [String] {
        var out: [String] = []
        func shown(_ text: String) -> String { TerminalText.escaped(text) }
        if registration.name != name { out.append("the distribution is named \(shown(registration.name)), not \(name)") }
        if registration.version != 2 { out.append("it runs on WSL \(registration.version), not WSL 2") }
        if registration.flags & flagsOn != 0 {
            out.append("its flags (0x\(String(registration.flags, radix: 16))) let it start Windows programs, put Windows' PATH in its own or mount Windows' drives")
        }
        if registration.defaultUid == 0 { out.append("its default user is root") }
        let home = localAppData.hasSuffix("\\") ? "\(localAppData)xless\\wsl" : "\(localAppData)\\xless\\wsl"
        if !ProjectPath.isInsideOnWindows(registration.basePath, home) { out.append("its files are in \(shown(registration.basePath)), not in \(shown(home))") }
        return out
    }
}
