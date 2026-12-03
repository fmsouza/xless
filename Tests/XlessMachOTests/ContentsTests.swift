import Foundation
import Testing
@testable import XlessMachO

@Test func symbolsSplitImportsFromDefinitions() throws {
    let image = FakeImage(imports: ["_stat", "_OBJC_CLASS_$_NSUserDefaults"], defines: ["_main", "_OBJC_CLASS_$_GADMobileAds"]).data()
    let symbols = try MachO.symbols(in: image)
    #expect(symbols.imported == ["_stat", "_OBJC_CLASS_$_NSUserDefaults"])
    #expect(symbols.defined == ["_main", "_OBJC_CLASS_$_GADMobileAds"])
}

@Test func symbolsOfEverySliceOfAFatImage() throws {
    let a = FakeImage(imports: ["_stat"]).data()
    let b = FakeImage(cpu: 0x01000007, imports: ["_stat$INODE64"]).data()
    #expect(try MachO.symbols(in: MachO.makeFat([a, b])).imported == ["_stat", "_stat$INODE64"])
}

@Test func anImageWithoutASymbolTableHasNoSymbols() throws {
    let image = thinWithLibs(dylibs: ["/usr/lib/libSystem.B.dylib"], rpaths: [])
    #expect(try MachO.symbols(in: image).imported.isEmpty)
}

@Test func cStringsOfTheNamedSections() throws {
    let image = FakeImage(sections: [("__cstring", ["https://example.com", "hello"]), ("__objc_classname", ["GADMobileAds"])]).data()
    #expect(try MachO.cStrings(in: image, sections: ["__cstring"]) == ["https://example.com", "hello"])
    #expect(try MachO.cStrings(in: image, sections: ["__objc_classname"]) == ["GADMobileAds"])
    #expect(try MachO.cStrings(in: image, sections: ["__other"]).isEmpty)
}

@Test func signedEntitlementsAreTheSignaturesEntitlementsBlob() throws {
    let xml = Data("<plist><dict><key>get-task-allow</key><true/></dict></plist>".utf8)
    #expect(try MachO.signedEntitlements(in: FakeImage(entitlements: xml).data()) == xml)
    #expect(try MachO.signedEntitlements(in: FakeImage().data()) == nil)
}

@Test func aSignatureOutsideTheImageIsRefused() throws {
    var image = FakeImage(entitlements: Data("<plist/>".utf8)).data()
    image.removeLast(10)
    #expect(throws: MachOError.self) { try MachO.signedEntitlements(in: image) }
}

@Test func symbolsOfGarbageAreRefused() {
    #expect(throws: MachOError.self) { try MachO.symbols(in: Data("not a binary".utf8)) }
}
