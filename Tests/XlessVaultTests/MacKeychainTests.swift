#if os(macOS)
import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

/// A throwaway keychain file, made and unlocked with `security` (a random password, for this test only), and deleted.
private struct ThrowawayKeychain {
    let dir: URL
    var path: String { dir.appendingPathComponent("xless-test.keychain-db").path }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-keychain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let password = UUID().uuidString
        try Self.security(["create-keychain", "-p", password, path])
        try Self.security(["set-keychain-settings", path]) // no automatic lock while the test runs
        try Self.security(["unlock-keychain", "-p", password, path])
    }

    func cleanup() {
        try? Self.security(["delete-keychain", path])
        try? FileManager.default.removeItem(at: dir)
    }

    static func security(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw VaultError(.io, "security \(arguments[0]) failed", fix: "") }
    }
}

/// One at a time: `security create-keychain` and `delete-keychain` each rewrite the user's keychain search list.
@Suite(.serialized) struct MacKeychainTests {
@Test func theKeychainKeepsReplacesAndRemovesAnItem() throws {
    let keychain = try ThrowawayKeychain()
    defer { keychain.cleanup() }
    let items = try MacKeychain(path: keychain.path)
    #expect(try items.items().isEmpty)
    #expect(try items.value(of: "XLESS_DIST_KEY") == nil)
    try items.write("XLESS_DIST_KEY", description: #"{"kind":"signing-key"}"#, value: SecretBytes(copying: [0, 1, 2, 255]))
    #expect(try items.items() == [NativeItem(name: "XLESS_DIST_KEY", description: #"{"kind":"signing-key"}"#)])
    #expect(try items.value(of: "XLESS_DIST_KEY") == SecretBytes(copying: [0, 1, 2, 255]))
    try items.write("XLESS_DIST_KEY", description: #"{"certificateID":"C2","kind":"signing-key"}"#, value: SecretBytes(utf8: "new"))
    #expect(try items.items() == [NativeItem(name: "XLESS_DIST_KEY", description: #"{"certificateID":"C2","kind":"signing-key"}"#)])
    #expect(try items.value(of: "XLESS_DIST_KEY")?.utf8String() == "new")
    try items.remove("XLESS_DIST_KEY")
    try items.remove("XLESS_DIST_KEY")
    #expect(try items.items().isEmpty)
}

@Test func theKeychainBackedStorePassesItsProbe() throws {
    let keychain = try ThrowawayKeychain()
    defer { keychain.cleanup() }
    let store = NativeSecretStore(items: try MacKeychain(path: keychain.path))
    try store.probeWrites(reason: "the test")
    #expect(try store.existingCatalog().entries.isEmpty)
}

@Test func aKeychainThatIsNotThereIsAnErrorThatNamesTheFix() throws {
    let error = #expect(throws: VaultError.self) {
        try MacKeychain(path: "/nonexistent-\(UUID().uuidString)/x.keychain-db").items()
    }
    #expect(error?.kind == .nativeStore)
    #expect(error?.fix.contains("backend: vault") == true)
}
}
#endif
