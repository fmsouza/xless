import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif
import XlessCore
@testable import XlessRun

/// The check that a build started by the Windows xless makes in WSL before anything: every fact of xless's own distribution holds.
@Suite struct WSLBuildCheckTests {
    /// xless's distribution as it should be, its files and their owners told by dictionaries (so that the tests are the same as root).
    struct Fake {
        var release = "6.6.36.6-microsoft-standard-WSL2"
        var isWSL = true
        var uid: UInt32 = 1000
        var groups = ["xless"]
        var executable = WSLDistribution.xless
        var store = "/home/xless/.local/share/xless/vault"
        /// A directory for what is looked at in the file system itself: the sockets of /run/WSL.
        var root = ""
        var files: [String: String] = [
            "/etc/wsl.conf": WSLDistribution.wslConf,
            "/proc/self/mountinfo": "87 28 8:32 / / rw,relatime - ext4 /dev/sdc rw\n22 87 0:20 / /proc rw,nosuid - proc proc rw\n",
        ]
        var nodes: [String: WSLBuildCheck.Node] = [
            "/": .init(uid: 0, mode: 0o755, isLink: false),
            "/etc": .init(uid: 0, mode: 0o755, isLink: false),
            "/etc/wsl.conf": .init(uid: 0, mode: 0o644, isLink: false),
            "/opt": .init(uid: 0, mode: 0o755, isLink: false),
            "/opt/xless": .init(uid: 0, mode: 0o755, isLink: false),
            "/opt/xless/bin": .init(uid: 0, mode: 0o755, isLink: false),
            "/opt/xless/bin/xless": .init(uid: 0, mode: 0o755, isLink: false),
        ]

        var check: WSLBuildCheck {
            let files = files, nodes = nodes
            return WSLBuildCheck(isWSL: isWSL, release: release, uid: uid, groups: groups, executable: executable, store: store, root: root,
                                 node: { nodes[$0] }, read: { files[$0] })
        }
    }

    @Test func xlessOwnDistributionHasNoProblem() { #expect(Fake().check.problems() == []) }

    @Test func eachFactThatFailsIsSaid() {
        let cases: [(String, (inout Fake) -> Void)] = [
            ("WSL 2", { $0.release = "4.4.0-19041-Microsoft" }),
            ("WSL 2", { $0.isWSL = false }),
            ("[gpu] enabled=false", { $0.files["/etc/wsl.conf"] = "[interop]\nenabled=false\n" }),
            ("/etc/wsl.conf", { $0.files["/etc/wsl.conf"] = nil }),
            ("[user] default=xless", { $0.files["/etc/wsl.conf"]! += "[user]\ndefault=root\n" }),
            ("/etc/wsl.conf", { $0.nodes["/etc/wsl.conf"] = .init(uid: 1000, mode: 0o644, isLink: false) }),
            ("/etc/wsl.conf", { $0.nodes["/etc/wsl.conf"] = .init(uid: 0, mode: 0o666, isLink: false) }),
            ("/etc/wsl.conf", { $0.nodes["/etc/wsl.conf"]!.isLink = true }),
            ("/etc", { $0.nodes["/etc"] = .init(uid: 0, mode: 0o775, isLink: false) }),
            ("/mnt/c", { $0.files["/proc/self/mountinfo"]! += "83 28 0:51 / /mnt/c ro,noatime - 9p C:\\134 ro,aname=drvfs\n" }),
            ("/mnt/my disk", { $0.files["/proc/self/mountinfo"]! += "84 28 0:52 / /mnt/my\\040disk rw,noatime shared:9 master:1 - virtiofs drvfsd rw\n" }),
            ("/mnt/d", { $0.files["/proc/self/mountinfo"]! += "85 28 0:53 / /mnt/d rw - drvfs D: rw\n" }),
            ("/usr/lib/wsl/drivers", { $0.files["/proc/self/mountinfo"]! += "70 28 0:40 / /usr/lib/wsl/drivers ro - 9p drivers ro\n" }),
            ("/proc/self/mountinfo", { $0.files["/proc/self/mountinfo"] = nil }),
            ("mounted at -,", { $0.files["/proc/self/mountinfo"]! += "86 28 0:54 / - rw - 9p X: rw\n" }), // a mount point that is a lone -
            ("lines that cannot be read", { $0.files["/proc/self/mountinfo"]! += "86 28 0:54 / /mnt/x rw 9p X: rw\n" }),
            ("/dev/dxg", { $0.nodes["/dev/dxg"] = .init(uid: 0, mode: 0o666, isLink: false) }),
            ("root", { $0.uid = 0 }),
            ("sudo", { $0.groups = ["xless", "sudo"] }),
            ("wheel", { $0.groups = ["wheel"] }),
            ("sudo", { $0.nodes["/usr/bin/sudo"] = .init(uid: 0, mode: 0o4755, isLink: false) }),
            ("sudo", { $0.nodes["/bin/sudo"] = .init(uid: 0, mode: 0o4755, isLink: false) }),
            ("/opt/xless/bin/xless", { $0.nodes["/opt/xless/bin/xless"]!.isLink = true }),
            ("/opt/xless/bin/xless", { $0.nodes["/opt/xless/bin/xless"] = nil }),
            ("/opt/xless/bin/xless", { $0.nodes["/opt/xless/bin/xless"]!.mode = 0o757 }),
            ("/opt/xless/bin", { $0.nodes["/opt/xless/bin"] = .init(uid: 1000, mode: 0o755, isLink: false) }),
            ("/opt/xless", { $0.nodes["/opt/xless"] = .init(uid: 0, mode: 0o775, isLink: false) }),
            ("/opt", { $0.nodes["/opt"]!.isLink = true }),
            ("/home/xless/.local/bin/xless", { $0.executable = "/home/xless/.local/bin/xless" }),
            ("secret store", { $0.nodes["/home/xless/.local/share/xless/vault"] = .init(uid: 1000, mode: 0o700, isLink: false) }),
            ("secret store", { $0.store = "" }), // where it is cannot be told
            ("secret store", { $0.store = "vault" }),
        ]
        for (said, change) in cases {
            var fake = Fake()
            change(&fake)
            let problems = fake.check.problems()
            #expect(problems.count == 1 && problems[0].contains(said), "\(said): \(problems)")
            #expect(problems.allSatisfy { $0.contains("docs/security.md#a-build-started-by-windows") && !$0.contains("\n") }, "\(said): \(problems)")
        }
        var all = Fake()
        all.uid = 0
        all.nodes["/dev/dxg"] = .init(uid: 0, mode: 0o666, isLink: false)
        #expect(all.check.problems().count == 2)
    }

    /// Interop is told by the sockets of /run/WSL, in the file system, as `WindowsReach` tells it.
    @Test func interopThatIsOnOrCannotBeReadIsAProblem() throws {
        let root = "/tmp/xless-check-\(UUID().uuidString.prefix(8))" // (a socket's path is short)
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: "\(root)/run/WSL", withIntermediateDirectories: true)
        var fake = Fake()
        fake.root = root
        #expect(fake.check.problems() == [])
        #expect(makeSocket("\(root)/run/WSL/1_interop") && makeSocket("\(root)/run/WSL/900_interop"))
        let on = fake.check.problems()
        #expect(on.count == 1 && on[0].contains("interop"), "\(on)")
        try FileManager.default.removeItem(atPath: "\(root)/run/WSL")
        try Data().write(to: URL(fileURLWithPath: "\(root)/run/WSL")) // no directory: cannot be told
        let unread = fake.check.problems()
        #expect(unread.count == 1 && unread[0].contains("/run/WSL"), "\(unread)")
    }

    /// Of this system as it is: it runs, and outside WSL says so first.
    @Test func hereIsThisSystem() {
        let here = WSLBuildCheck.here(executable: "/nonexistent/xless", store: "/nonexistent/vault")
        #expect(here.uid == getuid() && here.executable == "/nonexistent/xless" && here.root == "")
        let problems = here.problems()
        #expect(problems.contains { $0.contains("/nonexistent/xless") })
        if !here.isWSL { #expect(problems.first?.contains("WSL 2") == true) }
        #expect(here.node("/") != nil && here.node("/nonexistent") == nil && here.read("/nonexistent") == nil)
    }
}
