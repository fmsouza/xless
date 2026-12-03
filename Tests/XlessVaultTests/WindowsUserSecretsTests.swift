#if os(Windows)
import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

// Windows' own DPAPI and Credential Manager, for real: each test uses a credential of its own (`xless-test:<random>`) and removes it.
// DPAPIStoreTests has the store's logic against a fake.

private func testTarget() -> String { "xless-test:\(UUID().uuidString.lowercased())" }

@Test func dpapiSealsForThisUserAndOpensWithTheSameEntropyOnly() throws {
    let windows = WindowsUserSecretsOnWindows()
    let secret = SecretBytes(copying: (0..<32).map { UInt8($0 * 7 & 0xff) })
    let sealed = try windows.protect(secret, entropy: Data("xless-test/1\u{0}one".utf8), description: "xless test")
    #expect(sealed.count > secret.count)
    #expect(sealed.range(of: secret.withUnsafeBytes { Data($0) }) == nil)
    #expect(try windows.unprotect(sealed, entropy: Data("xless-test/1\u{0}one".utf8)) == secret)
    let other = #expect(throws: WindowsSystemError.self) { _ = try windows.unprotect(sealed, entropy: Data("xless-test/1\u{0}two".utf8)) }
    #expect(other?.call == "CryptUnprotectData")
    #expect(other?.text.isEmpty == false)
    var altered = sealed
    altered[altered.count - 1] ^= 1
    #expect(throws: WindowsSystemError.self) { _ = try windows.unprotect(altered, entropy: Data("xless-test/1\u{0}one".utf8)) }
}

@Test func credentialManagerKeepsReplacesAndRemovesAGenericCredential() throws {
    let windows = WindowsUserSecretsOnWindows()
    let target = testTarget()
    defer { try? windows.deleteCredential(target) }
    #expect(try windows.readCredential(target) == nil)
    try windows.deleteCredential(target) // none: nothing
    let first = WindowsCredential(user: "store-one", blob: Data([0, 1, 2, 255]))
    try windows.writeCredential(target, first, comment: "xless test")
    #expect(try windows.readCredential(target) == first)
    let second = WindowsCredential(user: "store-two", blob: Data(repeating: 0x41, count: 2048))
    try windows.writeCredential(target, second, comment: "xless test")
    #expect(try windows.readCredential(target) == second)
    // More than an item may hold (CRED_MAX_CREDENTIAL_BLOB_SIZE, 2,560 bytes): refused, and the item is as it was.
    #expect(throws: WindowsSystemError.self) { try windows.writeCredential(target, WindowsCredential(user: "x", blob: Data(count: 4000)), comment: "") }
    #expect(try windows.readCredential(target) == second)
    try windows.deleteCredential(target)
    #expect(try windows.readCredential(target) == nil)
}

@Test func theWindowsStoreKeepsSecretsWithWindowsOwnKey() throws {
    let windows = WindowsUserSecretsOnWindows()
    let target = testTarget()
    defer { try? windows.deleteCredential(target) }
    let temp = try TempStore()
    defer { temp.cleanup() }
    let store = NativeSecretStore(items: DPAPIStore(system: windows, location: temp.location.windowsStore, target: target), lock: temp.location)

    try store.probeWrites(reason: "`xless secrets init`")
    let key = try #require(try windows.readCredential(target))
    #expect(key.blob.count > 32)
    // A 4096-bit RSA key's PEM is more than an item may hold; the store's file has no such limit.
    let big = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "QUJD", count: 800) + "\n-----END PRIVATE KEY-----\n"
    let metadata = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234")
    try store.update(reason: "importing") { _ in
        [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: metadata, secret: SecretBytes(utf8: "p8")),
         .add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: big))]
    }
    let catalog = try store.existingCatalog()
    let asc = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(asc.metadata == metadata)
    #expect(try store.secret(asc, in: catalog, reason: "test").utf8String() == "p8")
    #expect(try store.secret(try #require(catalog.entry(named: "XLESS_DIST_KEY")), in: catalog, reason: "test").utf8String() == big)
    try store.authenticate(asc, in: catalog, reason: "test")
    let file = String(decoding: try Data(contentsOf: temp.location.windowsStore.file), as: UTF8.self)
    #expect(!file.contains("QUJDQUJD"))

    // Its key removed in Credential Manager: an error that says so, never another store.
    try windows.deleteCredential(target)
    let gone = #expect(throws: VaultError.self) { _ = try store.secret(asc, in: catalog, reason: "test") }
    #expect(gone?.kind == .nativeStore)
    #expect(gone?.cause.contains(target) == true)
}

@Test func secretsMoveBetweenTheVaultAndTheWindowsStoreBothWays() throws {
    let windows = WindowsUserSecretsOnWindows()
    let target = testTarget()
    defer { try? windows.deleteCredential(target) }
    let vaultDir = try TempStore(), windowsDir = try TempStore()
    defer { vaultDir.cleanup(); windowsDir.cleanup() }
    try vaultDir.make()
    let metadata = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234", created: Date(timeIntervalSince1970: 1_700_000_000), role: "ADMIN")
    let big = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "QUJD", count: 800) + "\n-----END PRIVATE KEY-----\n"
    func vault() -> VaultSecretStore { VaultSecretStore(store: vaultDir.store, cache: nil, prompter: { ScriptedPrompter(["correct horse battery"]) }) }
    func dpapi() -> NativeSecretStore { NativeSecretStore(items: DPAPIStore(system: windows, location: windowsDir.location.windowsStore, target: target)) }
    let filled = vault()
    try filled.unlock(try filled.existingCatalog(), remember: nil, reason: "test")
    try filled.update(reason: "test") { _ in
        [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: metadata, secret: SecretBytes(utf8: "p8")),
         .add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "C1"), secret: SecretBytes(utf8: big)),
         .add(name: "BIN", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(copying: [0, 255, 10]))]
    }
    let there = try SecretMigration(source: vault(), target: dpapi()).run(names: [], move: true, replace: false)
    #expect(there.isComplete && there.removed.count == 3)
    #expect(try vault().existingCatalog().entries.isEmpty)
    let back = try SecretMigration(source: dpapi(), target: vault()).run(names: [], move: true, replace: false)
    #expect(back.isComplete && back.removed.count == 3)
    #expect(try dpapi().existingCatalog().entries.isEmpty)
    let store = vault(), catalog = try store.existingCatalog()
    let asc = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(asc.metadata == metadata)
    #expect(try store.secret(try #require(catalog.entry(named: "XLESS_DIST_KEY")), in: catalog, reason: "test").utf8String() == big)
    #expect(try store.secret(try #require(catalog.entry(named: "BIN")), in: catalog, reason: "test") == SecretBytes(copying: [0, 255, 10]))
}
#endif
