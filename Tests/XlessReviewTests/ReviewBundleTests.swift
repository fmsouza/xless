import Foundation
import Testing
@testable import XlessReview

private func sample() -> FakeApp {
    var app = FakeApp.ios(info: ["NSCameraUsageDescription": "Scan receipts", "Server": "https://api.example.com/v1"],
                          image: FakeImage(dylibs: ["/System/Library/Frameworks/Contacts.framework/Contacts", "@rpath/Ads.framework/Ads"],
                                           imports: ["_stat"], defines: ["_main"],
                                           sections: [("__cstring", ["http://localhost:8080/api", "plain"]), ("__objc_classname", ["AppDelegate"])],
                                           entitlements: Data(#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>get-task-allow</key><true/></dict></plist>"#.utf8)))
    app.framework("Ads", image: FakeImage(build: nil), privacy: FakeApp.privacy(["NSPrivacyAccessedAPICategoryUserDefaults"]))
    app.files["PrivacyInfo.xcprivacy"] = FakeApp.plistData(FakeApp.privacy(["NSPrivacyAccessedAPICategoryFileTimestamp"]))
    app.files["Kit_Privacy.bundle/PrivacyInfo.xcprivacy"] = FakeApp.plistData(FakeApp.privacy(["NSPrivacyAccessedAPICategoryDiskSpace"]))
    app.files["main.jsbundle"] = Data(#"fetch("https://192.168.1.4/x");var a="text""#.utf8)
    app.files["embedded.mobileprovision"] = Data("....<key>ProvisionedDevices</key>....".utf8)
    return app
}

private func checkSample(_ b: ReviewBundle, root: String) {
    #expect(b.platform == "IOS" && !b.simulator)
    #expect(b.app.kind == .app && b.app.path == root)
    #expect(b.app.info["CFBundleIdentifier"] as? String == "com.example.hello")
    #expect(b.app.linked == ["/System/Library/Frameworks/Contacts.framework/Contacts", "@rpath/Ads.framework/Ads"])
    #expect(b.app.imports == ["_stat"])
    #expect(b.app.classNames == ["AppDelegate"])
    #expect(b.app.signed && b.app.entitlements?["get-task-allow"] as? Bool == true)
    #expect(b.app.privacyManifest != nil && b.app.privacyManifestPath == "\(root)/PrivacyInfo.xcprivacy")
    #expect(b.app.archs == ["arm64"])
    #expect(b.components.map(\.path) == [root, "\(root)/Frameworks/Ads.framework"])
    #expect(b.components[1].kind == .framework && !b.components[1].signed && b.components[1].privacyManifest != nil)
    #expect(b.resourceManifests.map(\.path) == ["\(root)/Kit_Privacy.bundle/PrivacyInfo.xcprivacy"])
    #expect(Set(b.urls.map(\.url)) == ["http://localhost:8080/api", "https://api.example.com/v1", "https://192.168.1.4/x"])
    #expect(b.developmentProfile)
}

@Test func readsAnAppDirectory() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    checkSample(try ReviewBundle.read(try sample().writeApp(in: dir)), root: "Hello.app")
}

@Test func readsAnIPA() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    checkSample(try ReviewBundle.read(try sample().writeIPA(in: dir)), root: "Hello.ipa:Payload/Hello.app")
}

@Test func anUnsignedAppHasNoEntitlements() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let b = try ReviewBundle.read(try FakeApp.ios().writeApp(in: dir))
    #expect(!b.app.signed && b.app.entitlements == nil && !b.developmentProfile)
}

@Test func aMacAppIsReadFromItsContents() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    var app = FakeApp()
    app.files["Contents/Info.plist"] = FakeApp.plistData(["CFBundleExecutable": "Hello", "CFBundleIdentifier": "com.example.mac"])
    app.files["Contents/MacOS/Hello"] = FakeImage(cpu: 0x01000007, build: (1, 0x0e0000, 0x1a0000)).data()
    app.files["Contents/Resources/PrivacyInfo.xcprivacy"] = FakeApp.plistData(FakeApp.privacy([]))
    app.files["Contents/Frameworks/Kit.framework/Resources/Info.plist"] = FakeApp.plistData(["CFBundleExecutable": "Kit"])
    app.files["Contents/Frameworks/Kit.framework/Kit"] = FakeImage(build: (1, 0x0e0000, 0x1a0000)).data()
    let b = try ReviewBundle.read(try app.writeApp(in: dir))
    #expect(b.platform == "MAC_OS")
    #expect(b.app.archs == ["x86_64"])
    #expect(b.app.privacyManifestPath == "Hello.app/Contents/Resources/PrivacyInfo.xcprivacy")
    #expect(b.components.map(\.path) == ["Hello.app", "Hello.app/Contents/Frameworks/Kit.framework"])
}

@Test func whatIsNotAnAppIsRefused() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(throws: ReviewBundle.Problem.self) { try ReviewBundle.read(dir.appendingPathComponent("missing.app")) }
    let pkg = dir.appendingPathComponent("Hello.pkg")
    try Data("xar!".utf8).write(to: pkg)
    #expect(throws: ReviewBundle.Problem.self) { try ReviewBundle.read(pkg) }
    var zip = FakeZip()
    zip.add("readme.txt", "no app here")
    let ipa = dir.appendingPathComponent("Empty.ipa")
    try zip.data().write(to: ipa)
    #expect(throws: ReviewBundle.Problem.self) { try ReviewBundle.read(ipa) }
    var broken = FakeApp.ios()
    broken.files["Hello"] = Data("not a binary".utf8)
    #expect(throws: ReviewBundle.Problem.self) { try ReviewBundle.read(try broken.writeApp(in: dir.appendingPathComponent("b"))) }
}
