import CXlessProcess
import Foundation
import XlessCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif

/// What a build started by the Windows xless checks in WSL before it starts anything (#200): that it is in xless's own distribution,
/// as `WSLDistribution` says it must be, and that nothing of it is in reach of the build user, or of Windows. One sentence per fact that
/// does not hold (docs/security.md#a-build-started-by-windows); none: the build may run.
struct WSLBuildCheck {
    /// What `lstat` says of a path.
    struct Node: Equatable {
        var uid: UInt32
        /// The permission bits.
        var mode: UInt32
        var isLink: Bool
    }

    /// The kernel is WSL's.
    var isWSL: Bool
    /// The kernel's release, as `uname -r` says it.
    var release: String
    /// The user this runs as, and the names of its groups.
    var uid: UInt32
    var groups: [String]
    /// The xless that runs (its path, links resolved).
    var executable: String
    /// Every place where secrets of this user may be (`RunContext.secretPlaces`).
    var secretPlaces: [String]
    /// Where /run/WSL is looked at, in the file system itself (tests); "" is /.
    var root: String
    /// `lstat` of a path; nil: nothing is there (or it cannot be seen).
    var node: (String) -> Node?
    /// The text of a file; nil: it cannot be read.
    var read: (String) -> String?

    static let anchor = "docs/security.md#a-build-started-by-windows"
    /// Who may become root without a password asked of them, on Debian, Ubuntu and Fedora.
    static let admins: Set<String> = ["sudo", "admin", "wheel"]
    static let sudo = ["/usr/bin/sudo", "/bin/sudo", "/usr/sbin/sudo"]

    func problems() -> [String] {
        var out: [String] = []
        func say(_ sentence: String) { out.append("\(sentence) (\(Self.anchor))") }
        func list(_ paths: [String]) -> String { paths.map(RunText.printable).joined(separator: ", ") }
        let terminate = "then wsl --terminate \(WSLDistribution.name)"

        if !isWSL || !release.lowercased().contains("wsl2") {
            say("this is not WSL 2 (the kernel is \(RunText.printable(release))): a build started by the Windows xless runs in xless's own WSL 2 distribution only")
        }
        if let text = read("/etc/wsl.conf") {
            let unmet = WSLDistribution.unmet(WSLConf(text))
            if !unmet.isEmpty {
                say("/etc/wsl.conf does not say \(unmet.map(\.line).joined(separator: ", ")) so that WSL reads it for certain: put that into it, \(terminate)")
            }
        } else { say("/etc/wsl.conf cannot be read, so what WSL does here cannot be told: write it as root, \(terminate)") }
        let conf = changeable(["/", "/etc", "/etc/wsl.conf"])
        if !conf.isEmpty { say("/etc/wsl.conf could be changed by another user than root (\(list(conf))): give it and its directories to root, writable by root alone") }
        switch WindowsReach.interop(root) {
        case true?: say("interop is on: the build could start a Windows program, wsl.exe -u root too. Put [interop] enabled=false into /etc/wsl.conf, \(terminate)")
        case nil: say("/run/WSL cannot be read, so whether interop is on cannot be told")
        default: break
        }
        if let text = read("/proc/self/mountinfo") {
            let lines = text.split(separator: "\n").count, mounts = WindowsReach.mounts(text)
            let windows = mounts.filter { WindowsReach.windowsTypes.contains($0.type) }.map(\.point)
            if !windows.isEmpty {
                say("Windows' files are mounted at \(list(windows)), to be read at least: put [automount] enabled=false, [automount] mountFsTab=false and [gpu] enabled=false into /etc/wsl.conf, \(terminate)")
            }
            if mounts.count != lines { say("/proc/self/mountinfo has lines that cannot be read, so what is mounted cannot be told") }
        } else { say("/proc/self/mountinfo cannot be read, so what is mounted cannot be told") }
        if node("/dev/dxg") != nil { say("Windows' GPU is shared with this distribution (/dev/dxg): put [gpu] enabled=false into /etc/wsl.conf, \(terminate)") }
        if uid == 0 { say("this runs as root: a build started by Windows runs as the user \(WSLDistribution.user), who cannot become root") }
        let admin = groups.filter(Self.admins.contains)
        if !admin.isEmpty { say("the user is in \(admin.joined(separator: ", ")), so the build could become root: take the user \(WSLDistribution.user) out of it") }
        let installed = Self.sudo.filter { node($0) != nil }
        if !installed.isEmpty { say("sudo is installed (\(list(installed))), so the build could ask to become root: remove it from xless's distribution") }
        if executable != WSLDistribution.xless {
            say("this xless is \(RunText.printable(executable)), not \(WSLDistribution.xless), which only root may change: install xless there as root (install.sh --prefix /opt/xless)")
        } else {
            var paths = ["/"], path = ""
            for part in executable.split(separator: "/") { path += "/\(part)"; paths.append(path) }
            let open = changeable(paths)
            if !open.isEmpty { say("\(list(open)) could be changed by another user than root, and with it the xless that runs here: give \(open.count == 1 ? "it" : "them") to root, writable by root alone") }
        }
        if secretPlaces.isEmpty || !secretPlaces.allSatisfy({ $0.hasPrefix("/") }) {
            say("where secrets of this user may be cannot be told (\(list(secretPlaces))), so whether some are in this distribution cannot either")
        } else {
            let found = secretPlaces.filter { node($0) != nil }
            if !found.isEmpty {
                say("secrets of this user may be in this distribution (\(list(found))), where build code could read them: the Windows xless's store is the only one for builds started by Windows; move them there (xless secrets migrate, xless secrets import-env), then remove them")
            }
        }
        return out
    }

    /// Of `paths`, those that are not there, are links, or that another user than root may change.
    private func changeable(_ paths: [String]) -> [String] {
        paths.filter { path in
            guard let node = node(path) else { return true }
            return node.isLink || node.uid != 0 || node.mode & 0o022 != 0
        }
    }
}

extension WSLBuildCheck {
    /// Of this system, as it is.
    static func here(executable: String, secretPlaces: [String]) -> WSLBuildCheck {
        var name = utsname()
        let release = uname(&name) == 0 ? withUnsafeBytes(of: name.release) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : ""
        return WSLBuildCheck(isWSL: xless_is_wsl_kernel() == 1, release: release, uid: getuid(), groups: groupNames(), executable: executable, secretPlaces: secretPlaces, root: "",
                             node: { path in
                                 var info = stat()
                                 guard lstat(path, &info) == 0 else { return nil }
                                 return Node(uid: UInt32(info.st_uid), mode: UInt32(info.st_mode) & 0o7777, isLink: info.st_mode & S_IFMT == S_IFLNK)
                             },
                             read: { FileManager.default.contents(atPath: $0).map { String(decoding: $0, as: UTF8.self) } })
    }

    /// The home directory of this process's user, as the user database has it (whatever HOME says); nil: it has none.
    static func passwdHome() -> String? {
        var entry = passwd(), result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1 << 16)
        guard getpwuid_r(getuid(), &entry, &buffer, buffer.count, &result) == 0, result != nil, let dir = entry.pw_dir else { return nil }
        let home = String(cString: dir)
        return home.hasPrefix("/") ? home : nil
    }

    /// The names of this process's groups; one without a name is its number.
    private static func groupNames() -> [String] {
        let count = getgroups(0, nil)
        var ids = [gid_t](repeating: 0, count: Int(max(count, 0)))
        let got = count > 0 ? getgroups(count, &ids) : 0
        var names: [String] = []
        for id in Array(ids.prefix(Int(max(got, 0)))) + [getgid(), getegid()] {
            var entry = group(), result: UnsafeMutablePointer<group>?
            var buffer = [CChar](repeating: 0, count: 1 << 16)
            let name = getgrgid_r(id, &entry, &buffer, buffer.count, &result) == 0 && result != nil ? String(cString: entry.gr_name) : "\(id)"
            if !names.contains(name) { names.append(name) }
        }
        return names
    }
}
