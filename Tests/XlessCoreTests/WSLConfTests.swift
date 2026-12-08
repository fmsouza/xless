import Testing
@testable import XlessCore

/// /etc/wsl.conf as xless reads it: only what WSL takes for certain is taken.
@Suite struct WSLConfTests {
    @Test func whatWSLTakesForCertainIsTaken() {
        let conf = WSLConf(" [Interop] \r\n# x\n Enabled = FALSE # y\r\n[automount]\nenabled=0\n[gpu]\nenabled = \"false\"\n[network]\ngenerateHosts=TRUE\n")
        #expect(conf.isReadable)
        #expect(conf.isFalse("interop", "enabled") && conf.isFalse("automount", "enabled") && conf.isFalse("gpu", "enabled"))
        #expect(conf.isFalse("INTEROP", "ENABLED"))
        #expect(conf.isTrue("network", "generatehosts") && !conf.isFalse("network", "generateHosts"))
        #expect(!conf.isTrue("interop", "enabled"))
    }

    @Test func aLaterTrueOrAnUnreadableTextIsNotOff() {
        #expect(!WSLConf("[interop]\nenabled=false\nenabled=true\n").isFalse("interop", "enabled"))
        #expect(!WSLConf("[interop]\nenabled=false \\\n").isFalse("interop", "enabled"))
        #expect(!WSLConf("[interop]\nenabled=false \\\n").isReadable)
        #expect(!WSLConf("[automount]\nenabled=false\n").isFalse("interop", "enabled")) // the wrong section
        #expect(!WSLConf("\u{FEFF}[interop]\nenabled=false\n").isFalse("interop", "enabled")) // a BOM: not taken
        #expect(!WSLConf("").isFalse("interop", "enabled"))
        #expect(!WSLConf("[interop]\nenabled=no\n").isFalse("interop", "enabled") && !WSLConf("[interop]\nenabled=no\n").isTrue("interop", "enabled"))
        // a Kelvin sign is not a k, nor a dotted I an i
        #expect(!WSLConf("[\u{130}nterop]\nenabled=false\n").isFalse("interop", "enabled"))
    }

    @Test func valuesAreAsSaid() {
        #expect(WSLConf("[user]\ndefault = xless\n").values("user", "default") == ["xless"])
        #expect(WSLConf("[user]\ndefault = XLess # me\ndefault=b\n").values("User", "Default") == ["XLess", "b"])
        #expect(WSLConf("[user]\ndefault = xless\\\n").values("user", "default") == [])
        #expect(WSLConf("[user]\n").values("user", "default") == [])
    }
}
