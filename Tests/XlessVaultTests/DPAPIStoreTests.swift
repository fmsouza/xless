import Crypto
import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

/// Windows' DPAPI and Credential Manager in memory, the way `DPAPIStore` uses them: a seal that opens with its own entropy
/// only (else ERROR_INVALID_DATA, as CryptUnprotectData), generic credentials by target, and failures on demand.
final class FakeWindows: WindowsUserSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: [String: (credential: WindowsCredential, comment: String)] = [:]
    /// Per call ("protect", "unprotect", "read", "write", "delete"): the Windows error it fails with.
    var failing: [String: UInt32] = [:]
    /// Runs after a credential was written (to break what comes next).
    var afterWrite: (() -> Void)?
    private(set) var calls: [String] = []

    private func fail(_ call: String) throws {
        calls.append(call)
        if let code = failing[call] { throw WindowsSystemError(call: call, code: code, text: "fake failure") }
    }

    func protect(_ secret: SecretBytes, entropy: Data, description: String) throws -> Data {
        try lock.withLock {
            try fail("protect")
            var out = Data("DPAPI".utf8)
            withUnsafeBytes(of: UInt32(entropy.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(entropy)
            secret.withUnsafeBytes { out.append(contentsOf: $0.map { $0 ^ 0x5a }) }
            return out
        }
    }

    func unprotect(_ sealed: Data, entropy: Data) throws -> SecretBytes {
        try lock.withLock {
            try fail("unprotect")
            let bytes = [UInt8](sealed)
            guard bytes.count >= 9, Data(bytes[0..<5]) == Data("DPAPI".utf8) else { throw WindowsSystemError(call: "CryptUnprotectData", code: 13, text: "The data is invalid.") }
            let length = Int(bytes[5..<9].reduce(0) { $0 << 8 | UInt32($1) })
            guard bytes.count >= 9 + length, Data(bytes[9..<(9 + length)]) == entropy else {
                throw WindowsSystemError(call: "CryptUnprotectData", code: 13, text: "The data is invalid.")
            }
            return SecretBytes(copying: bytes[(9 + length)...].map { $0 ^ 0x5a })
        }
    }

    func readCredential(_ target: String) throws -> WindowsCredential? {
        try lock.withLock {
            try fail("read")
            return credentials[target]?.credential
        }
    }

    func writeCredential(_ target: String, _ credential: WindowsCredential, comment: String) throws {
        try lock.withLock {
            try fail("write")
            credentials[target] = (credential, comment)
        }
        afterWrite?()
    }

    func deleteCredential(_ target: String) throws {
        try lock.withLock {
            try fail("delete")
            credentials[target] = nil
        }
    }

    func credential(_ target: String = DPAPIStore.target) -> WindowsCredential? { lock.withLock { credentials[target]?.credential } }
    func comment(_ target: String = DPAPIStore.target) -> String? { lock.withLock { credentials[target]?.comment } }
    func set(_ credential: WindowsCredential, _ target: String = DPAPIStore.target) { lock.withLock { credentials[target] = (credential, "set by the test") } }
}

private struct WindowsFixture {
    let temp: TempStore
    let windows = FakeWindows()
    let items: DPAPIStore
    let store: NativeSecretStore

    init() throws {
        temp = try TempStore()
        items = DPAPIStore(system: windows, location: temp.location.windowsStore)
        store = NativeSecretStore(items: items, lock: temp.location)
    }

    var file: URL { temp.location.windowsStore.file }
    func text() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    /// The file with `text`, written in place (the same file, so it stays as private as it was made).
    func rewrite(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
    }
    func cleanup() { temp.cleanup() }
}

private let ascMetadata = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234", created: Date(timeIntervalSince1970: 1_700_000_000), role: "APP_MANAGER")
private let p8 = "-----BEGIN PRIVATE KEY-----\nMIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQg\n-----END PRIVATE KEY-----\n"

private func error(_ body: () throws -> Void) -> VaultError? { #expect(throws: VaultError.self) { try body() } }

@Test func theWindowsStoreIsMadeByItsFirstWriteAndKeepsEveryKind() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    #expect(f.items.backend == "windows")
    #expect(f.store.place.contains("secrets-windows.vault") && f.store.place.contains("Credential Manager"))
    #expect(try f.store.existingCatalog().entries.isEmpty)
    #expect(f.windows.credential() == nil)
    #expect(!FileManager.default.fileExists(atPath: f.file.path))

    // A 4096-bit RSA key's PEM is larger than a Credential Manager item may be (2,560 bytes): the file has no limit.
    let big = String(repeating: "A", count: 5000)
    try f.store.update(reason: "importing") { _ in
        [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: ascMetadata, secret: SecretBytes(utf8: p8)),
         .add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "CERT1", certificateType: "DISTRIBUTION"), secret: SecretBytes(utf8: big)),
         .add(name: "XLESS_APNS_KEY", kind: .authKey, metadata: VaultEntry.Metadata(keyID: "K1", services: "apns"), secret: SecretBytes(utf8: "p8")),
         .add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "hunter2\n")),
         .add(name: "XLESS_WEBHOOK_SECRET.1", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(copying: [0, 255, 10, 0]))]
    }
    let catalog = try f.store.existingCatalog()
    #expect(catalog.entries.map(\.name).sorted() == ["ASC_KEY_P8@ABCDE12345", "XLESS_APNS_KEY", "XLESS_DEMO_PASSWORD", "XLESS_DIST_KEY", "XLESS_WEBHOOK_SECRET.1"])
    let asc = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(asc.kind == .ascAPIKey && asc.metadata == ascMetadata)
    #expect(catalog.entry(named: "XLESS_APNS_KEY")?.metadata.services == "apns")
    #expect(try f.store.secret(asc, in: catalog, reason: "test").utf8String() == p8)
    #expect(try f.store.secret(try #require(catalog.entry(named: "XLESS_DIST_KEY")), in: catalog, reason: "test").utf8String() == big)
    #expect(try f.store.secret(try #require(catalog.entry(named: "XLESS_WEBHOOK_SECRET.1")), in: catalog, reason: "test") == SecretBytes(copying: [0, 255, 10, 0]))
    try f.store.authenticate(asc, in: catalog, reason: "test")

    // One item, for the store's key: its user is the store's ID, sealed with that ID as DPAPI's entropy.
    let text = try f.text()
    let credential = try #require(f.windows.credential())
    let id = try #require(text.firstMatch(of: /"id" : "([0-9a-f-]+)"/)?.1)
    #expect(credential.user == String(id))
    #expect(f.windows.comment()?.contains("xless") == true)
    #expect(text.contains("\"format\" : \"xless-windows-vault\""))
    // Nothing secret in the file in clear; the IDs are, for `list`.
    for secret in ["hunter2", "MIGTAgEAMBMG", big] { #expect(!text.contains(secret)) }
    #expect(text.contains("2X9R4HXF34"))
}

@Test func theWindowsStoreListsWithoutItsKeyAndRemovesAndReplaces() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in
        [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one")),
         .add(name: "XLESS_B", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "two"))]
    }
    // Listing asks Windows nothing.
    f.windows.failing = ["read": 1312, "unprotect": 1312]
    #expect(try DPAPIStore(system: f.windows, location: f.temp.location.windowsStore).items().map(\.name) == ["XLESS_A", "XLESS_B"])
    f.windows.failing = [:]
    try f.store.update(reason: "replacing") { _ in
        [.replace(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(teamID: "ABCDE12345"), secret: SecretBytes(utf8: "uno")),
         .remove(name: "XLESS_B")]
    }
    let catalog = try f.store.existingCatalog()
    #expect(catalog.entries.map(\.name) == ["XLESS_A"])
    let a = try #require(catalog.entry(named: "XLESS_A"))
    #expect(a.metadata.teamID == "ABCDE12345")
    #expect(try f.store.secret(a, in: catalog, reason: "test").utf8String() == "uno")
    // Removing needs no key either.
    f.windows.failing = ["read": 1312, "unprotect": 1312]
    try f.store.update(reason: "removing") { _ in [.remove(name: "XLESS_A")] }
    #expect(try DPAPIStore(system: f.windows, location: f.temp.location.windowsStore).items().isEmpty)
}

@Test func xlessSecretsInitsTestWriteMakesAnEmptyWindowsStore() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.probeWrites(reason: "`xless secrets init`")
    #expect(FileManager.default.fileExists(atPath: f.file.path))
    #expect(f.windows.credential() != nil)
    #expect(try f.store.existingCatalog().entries.isEmpty)
}

@Test func aStoreFileWithoutItsKeyIsRefusedAndNothingIsMade() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one"))] }
    try f.windows.deleteCredential(DPAPIStore.target)
    let catalog = try f.store.existingCatalog()
    #expect(catalog.entries.map(\.name) == ["XLESS_A"])
    let read = error { _ = try f.store.secret(try #require(catalog.entry(named: "XLESS_A")), in: catalog, reason: "test") }
    #expect(read?.kind == .nativeStore)
    #expect(read?.cause.contains("Credential Manager has no \(DPAPIStore.target)") == true)
    #expect(read?.fix.contains("backend: vault") == true)
    let write = error { try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_B", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "two"))] } }
    #expect(write?.kind == .nativeStore)
    #expect(f.windows.credential() == nil)
}

@Test func aKeyWithoutItsStoreFileIsNeverReplaced() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    let other = WindowsCredential(user: "0b5e2a1c-0000-4000-8000-000000000000", blob: Data("someone's".utf8))
    f.windows.set(other)
    #expect(try f.store.existingCatalog().entries.isEmpty)
    let refused = error { try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one"))] } }
    #expect(refused?.kind == .nativeStore)
    #expect(refused?.cause.contains(other.user) == true)
    #expect(refused?.fix.contains("Credential Manager") == true)
    #expect(f.windows.credential() == other)
    #expect(!FileManager.default.fileExists(atPath: f.file.path))
}

@Test func theKeyOfAnotherStoreIsRefused() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one"))] }
    let mine = try #require(f.windows.credential())
    let catalog = try f.store.existingCatalog()
    let entry = try #require(catalog.entry(named: "XLESS_A"))

    // An item that says it is another store's.
    f.windows.set(WindowsCredential(user: "another-store", blob: mine.blob))
    let other = error { _ = try f.store.secret(entry, in: catalog, reason: "test") }
    #expect(other?.kind == .nativeStore)
    #expect(other?.cause.contains("another-store") == true)

    // One that claims this store's ID but was sealed for another (DPAPI's entropy is the ID).
    let foreign = try f.windows.protect(SecretBytes(count: 32), entropy: DPAPIStore.entropy(id: "another-store"), description: "x")
    f.windows.set(WindowsCredential(user: mine.user, blob: foreign))
    let sealed = error { _ = try f.store.secret(entry, in: catalog, reason: "test") }
    #expect(sealed?.kind == .nativeStore)
    #expect(sealed?.cause.contains("does not open") == true)

    // One sealed right, around a key that is not this store's: the key check says so.
    let wrong = try f.windows.protect(SecretBytes(count: 32), entropy: DPAPIStore.entropy(id: mine.user), description: "x")
    f.windows.set(WindowsCredential(user: mine.user, blob: wrong))
    let check = error { _ = try f.store.secret(entry, in: catalog, reason: "test") }
    #expect(check?.kind == .nativeStore)
    #expect(check?.cause.contains("not the key of") == true)

    f.windows.set(mine)
    #expect(try f.store.secret(entry, in: catalog, reason: "test").utf8String() == "one")
}

@Test func anAlteredEntryOfTheWindowsStoreNeverOpens() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: ascMetadata, secret: SecretBytes(utf8: p8))] }
    let altered = try f.text().replacingOccurrences(of: "2X9R4HXF34", with: "EVILKEY123")
    try f.rewrite(altered)
    let catalog = try f.store.existingCatalog()
    let entry = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(entry.metadata.keyID == "EVILKEY123") // listed as it is written
    #expect(error { try f.store.authenticate(entry, in: catalog, reason: "test") }?.kind == .tampered)
    let opened = error { _ = try f.store.secret(entry, in: catalog, reason: "test") }
    #expect(opened?.kind == .tampered)
    #expect(opened?.cause.contains("secrets-windows.vault") == true)
}

@Test func whatAnAuthenticatedCatalogSaysMustBeWhatTheStoreHolds() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(teamID: "ABCDE12345"), secret: SecretBytes(utf8: "one"))] }
    let stale = VaultEntry(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(teamID: "ZZZZZ99999"), sealed: Data())
    let catalog = SecretCatalog(id: "x", entries: [stale])
    #expect(error { try f.store.authenticate(stale, in: catalog, reason: "test") } != nil)
    let gone = VaultEntry(name: "XLESS_GONE", kind: .password, metadata: VaultEntry.Metadata(), sealed: Data())
    #expect(error { try f.store.authenticate(gone, in: catalog, reason: "test") }?.kind == .noEntry)
}

@Test func whenWindowsCannotKeepTheKeyNothingIsLeftBehind() throws {
    // No credentials in this logon session (OpenSSH): CredWriteW's ERROR_NO_SUCH_LOGON_SESSION.
    let f = try WindowsFixture()
    defer { f.cleanup() }
    f.windows.failing = ["write": 1312]
    let refused = error { try f.store.probeWrites(reason: "`xless secrets init`") }
    #expect(refused?.kind == .nativeStore)
    #expect(refused?.cause.contains("signed in") == true || refused?.cause.contains("signed-in") == true)
    #expect(refused?.fix.contains("backend: vault") == true)
    #expect(!FileManager.default.fileExists(atPath: f.file.path))
    #expect(f.windows.credential() == nil)

    // The key kept, then the file cannot be written: the key goes again. (Windows holds the directory open while it is used, so it
    // cannot be taken away there.)
    #if !os(Windows)
    let g = try WindowsFixture()
    defer { g.cleanup() }
    let directory = g.temp.location.directory
    g.windows.afterWrite = { try? FileManager.default.moveItem(at: directory, to: directory.appendingPathExtension("gone")) }
    #expect(error { try g.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one"))] } } != nil)
    #expect(g.windows.credential() == nil)
    #endif
}

@Test func windowsFailuresSayWhatHappenedAndWhatToDo() {
    func said(_ code: UInt32) -> VaultError {
        DPAPIStore.failure(WindowsSystemError(call: "CredWriteW", code: code, text: "Windows' words"), place: "the store", doing: "keep its key")
    }
    let logon = said(1312)
    #expect(logon.kind == .nativeStore)
    #expect(logon.cause.contains("OpenSSH"))
    #expect(logon.fix.contains("backend: vault"))
    let master = said(0x8009_000B)
    #expect(master.cause.contains("master key"))
    #expect(master.cause.contains("reset"))
    #expect(master.fix.contains("backend: vault"))
    #expect(said(2).cause.contains("profile"))
    #expect(said(13).cause.contains("does not open"))
    let other = said(31)
    #expect(other.cause.contains("CredWriteW") && other.cause.contains("Windows' words") && other.cause.contains("31"))
    // Never a value: these messages are made from the code and the call only.
    for e in [logon, master, other] { #expect(!e.description.contains("hunter2")) }
}

@Test func aWindowsStoreOfANewerXlessIsNotChanged() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    try f.store.update(reason: "importing") { _ in [.add(name: "XLESS_A", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "one"))] }
    try f.rewrite(try f.text().replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 9"))
    #expect(error { try f.store.update(reason: "importing") { _ in [.remove(name: "XLESS_A")] } }?.kind == .newerFormat)
    #expect(error { _ = try f.items.items() }?.kind == .newerFormat)
}

@Test func theStatusOfTheWindowsStoreSaysNothingIsAsked() throws {
    let f = try WindowsFixture()
    defer { f.cleanup() }
    let text = VaultReport.status(native: f.store, catalog: try f.store.existingCatalog())
    #expect(text.contains("secrets-windows.vault (its key in Windows Credential Manager), secrets.backend windows"))
    #expect(text.contains("Entries:  0"))
    #expect(text.contains("nothing is asked"))
    #expect(f.items.passwordChange.contains("Windows password"))
    #expect(f.items.howToRemove("XLESS_A").contains("xless secrets rm XLESS_A"))
}

@Test func aBackendThatIsNotHereIsAnErrorNotAnotherStore() throws {
    #if !os(Windows)
    let e = error { _ = try ConfiguredSecretStore.windows(env: [:]) }
    #expect(e?.kind == .unsupportedByBackend)
    #expect(e?.fix.contains("backend: vault") == true)
    #endif
}
