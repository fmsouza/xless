import Foundation
import Testing
@testable import XlessCore

/// xless's own WSL distribution: what it must be, and what keeps a build started by Windows from signing.
@Suite struct WSLDistributionTests {
    @Test func theConfIsWhatTheCheckWants() {
        #expect(WSLDistribution.unmet(WSLConf(WSLDistribution.wslConf)).isEmpty)
        #expect(WSLDistribution.unmet(WSLConf("[interop]\nenabled=false\n")).map(\.line) ==
            ["[interop] appendWindowsPath=false", "[automount] enabled=false", "[automount] mountFsTab=false", "[gpu] enabled=false", "[user] default=xless"])
        #expect(WSLDistribution.wslConf == "[interop]\nenabled=false\nappendWindowsPath=false\n[automount]\nenabled=false\nmountFsTab=false\n[gpu]\nenabled=false\n[user]\ndefault=xless\n")
        // a later saying, another user, or one said twice: not met
        #expect(WSLDistribution.unmet(WSLConf(WSLDistribution.wslConf + "[gpu]\nenabled=true\n")).map(\.line) == ["[gpu] enabled=false"])
        #expect(WSLDistribution.unmet(WSLConf(WSLDistribution.wslConf + "[user]\ndefault=root\n")).map(\.line) == ["[user] default=xless"])
        #expect(WSLDistribution.unmet(WSLConf(WSLDistribution.wslConf.replacingOccurrences(of: "default=xless", with: "default=XLESS"))).map(\.line) == ["[user] default=xless"])
        #expect(WSLDistribution.unmet(WSLConf(WSLDistribution.wslConf + "x=\\\n")).count == WSLDistribution.settings.count)
    }

    @Test func signingWaitsForEveryUnsettledQuestion() {
        #expect(WSLDistribution.unsettled.map(\.id) == ["drives-over-vsock", "crash-dump", "tty-with-piped-stdin", "runners"])
        #expect(!WSLDistribution.maySign)
        for question in WSLDistribution.unsettled {
            #expect(question.text.hasSuffix("(docs/research/wsl-builds.md#\(question.id))") && !question.text.contains("\n"), "\(question.id)")
        }
    }

    /// scripts/wsl-probe.ps1 makes a distribution to probe with the same /etc/wsl.conf, in a here-string of its own.
    @Test func theProbeWritesTheSameConf() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let probe = try String(contentsOf: root.appendingPathComponent("scripts/wsl-probe.ps1"), encoding: .utf8)
        #expect(probe.contains("@'\n" + WSLDistribution.wslConf + "'@"))
    }

    @Test func aRegistrationNotXlessOwnIsRefused() {
        let own = WSLDistribution.Registration(name: "xless", basePath: #"C:\Users\a\AppData\Local\xless\wsl\xless"#, version: 2, flags: 0, defaultUid: 1000)
        let local = #"C:\Users\a\AppData\Local"#
        #expect(WSLDistribution.problems(own, localAppData: local).isEmpty)
        #expect(WSLDistribution.problems(own.with(basePath: #"c:\users\A\appdata\local\XLESS\WSL\xless"#), localAppData: local).isEmpty)
        #expect(WSLDistribution.problems(own.with(flags: 0x8), localAppData: local).isEmpty)
        for bad in [own.with(name: "Ubuntu"), own.with(name: "XLESS"), own.with(version: 1), own.with(flags: 0x1), own.with(flags: 0x2), own.with(flags: 0x4), own.with(defaultUid: 0),
                    own.with(basePath: #"C:\Users\a\AppData\Local\Packages\Ubuntu"#), own.with(basePath: #"C:\Users\a\AppData\Local\xless\wslx"#),
                    own.with(basePath: #"C:\Users\a\AppData\Local\xless\wsl"#)] {
            #expect(WSLDistribution.problems(bad, localAppData: local).count == 1, "\(bad)")
        }
        #expect(WSLDistribution.problems(own.with(name: "Ubuntu").with(defaultUid: 0), localAppData: local).count == 2)
    }
}

extension WSLDistribution.Registration {
    func with(name: String? = nil, basePath: String? = nil, version: Int? = nil, flags: UInt32? = nil, defaultUid: UInt32? = nil) -> Self {
        Self(name: name ?? self.name, basePath: basePath ?? self.basePath, version: version ?? self.version, flags: flags ?? self.flags, defaultUid: defaultUid ?? self.defaultUid)
    }
}
