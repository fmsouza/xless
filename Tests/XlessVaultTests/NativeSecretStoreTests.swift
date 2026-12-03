import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

/// An operating system's credential store in memory, the way the Keychain (`MacKeychain`) behaves: named items with a
/// description and a value, an add that replaces in place, and failures on demand.
final class FakeNativeStore: NativeCredentialStore, @unchecked Sendable {
    let place: String
    let backend: String
    private let lock = NSLock()

    /// - Parameter backend: which system store it stands for ("keychain", "windows", "secret-service").
    init(backend: String = "keychain") {
        self.backend = backend
        place = "the fake \(backend)"
    }
    private var stored: [String: (description: String, value: [UInt8])] = [:]
    /// Items of other programs, or of no valid xless name: listed by `items()` only when xless's own would be.
    var listedCount = 0
    var writes = 0
    /// Values read.
    var reads = 0
    var failWrite = false
    var failRemove = false
    /// How many more writes succeed before the store fails (an interruption); nil: no limit.
    var writesAllowed: Int? = nil
    /// What a read gives back instead of the value (a store that mangles it).
    var readBack: [UInt8]? = nil

    func set(_ name: String, description: String, value: String) {
        lock.withLock { stored[name] = (description, Array(value.utf8)) }
    }

    func has(_ name: String) -> Bool { lock.withLock { stored[name] != nil } }
    var names: [String] { lock.withLock { stored.keys.sorted() } }

    func items() throws -> [NativeItem] {
        lock.withLock {
            listedCount += 1
            return stored.keys.sorted().map { NativeItem(name: $0, description: stored[$0]!.description) }
        }
    }

    func value(of name: String) throws -> SecretBytes? {
        try lock.withLock {
            reads += 1
            guard let item = stored[name] else { return nil }
            if let readBack { return SecretBytes(copying: readBack) }
            return SecretBytes(copying: item.value)
        }
    }

    func write(_ name: String, description: String, value: SecretBytes) throws {
        try lock.withLock {
            writes += 1
            if let allowed = writesAllowed {
                guard allowed > 0 else { throw VaultError(.nativeStore, "\(place) went away before \(name)", fix: "run it again") }
                writesAllowed = allowed - 1
            }
            if failWrite { throw VaultError(.nativeStore, "\(place) refused to keep \(name)", fix: "unlock it") }
            stored[name] = (description, value.withUnsafeBytes { Array($0) })
        }
    }

    func remove(_ name: String) throws {
        try lock.withLock {
            if failRemove { throw VaultError(.nativeStore, "\(place) refused to remove \(name)", fix: "unlock it") }
            stored[name] = nil
        }
    }

    func howToRemove(_ name: String) -> String { "remove it with the fake's own tool (\(name))" }
}

private let ascMetadata = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234", created: Date(timeIntervalSince1970: 1_700_000_000), role: "APP_MANAGER")

@Test func aNativeStoreKeepsEveryKindWithItsMetadataAndGivesItBack() throws {
    let fake = FakeNativeStore()
    let store = NativeSecretStore(items: fake)
    #expect(try store.existingCatalog().entries.isEmpty)
    let p8 = "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n"
    try store.update(reason: "importing") { _ in
        [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: ascMetadata, secret: SecretBytes(utf8: p8)),
         .add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "CERT1", certificateType: "DISTRIBUTION"), secret: SecretBytes(utf8: "pem")),
         .add(name: "XLESS_APNS_KEY", kind: .authKey, metadata: VaultEntry.Metadata(keyID: "K1", services: "apns"), secret: SecretBytes(utf8: "p8")),
         .add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "hunter2\n")),
         .add(name: "XLESS_WEBHOOK_SECRET.1", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(copying: [0, 255, 10, 0]))]
    }
    let catalog = try store.existingCatalog()
    #expect(catalog.entries.map(\.name).sorted() == ["ASC_KEY_P8@ABCDE12345", "XLESS_APNS_KEY", "XLESS_DEMO_PASSWORD", "XLESS_DIST_KEY", "XLESS_WEBHOOK_SECRET.1"])
    let asc = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(asc.kind == .ascAPIKey)
    #expect(asc.metadata == ascMetadata)
    #expect(catalog.entry(named: "XLESS_DIST_KEY")?.metadata.certificateType == "DISTRIBUTION")
    #expect(catalog.entry(named: "XLESS_APNS_KEY")?.metadata.services == "apns")
    #expect(try store.secret(asc, in: catalog, reason: "test").utf8String() == p8)
    // A value is bytes, not text: the Keychain keeps any.
    let webhook = try #require(catalog.entry(named: "XLESS_WEBHOOK_SECRET.1"))
    #expect(try store.secret(webhook, in: catalog, reason: "test") == SecretBytes(copying: [0, 255, 10, 0]))
    #expect(catalog.isWritable)
    try catalog.requireWritable()
}

@Test func aNativeStoreReplacesInPlaceAndRemoves() throws {
    let fake = FakeNativeStore()
    let store = NativeSecretStore(items: fake)
    try store.update(reason: "t") { _ in [.add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "old"))] }
    try store.update(reason: "t") { _ in
        [.replace(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "C2"), secret: SecretBytes(utf8: "new"))]
    }
    let catalog = try store.existingCatalog()
    let entry = try #require(catalog.entry(named: "XLESS_DIST_KEY"))
    #expect(entry.metadata.certificateID == "C2")
    #expect(try store.secret(entry, in: catalog, reason: "t").utf8String() == "new")
    // A replace that the store refuses leaves what was there.
    fake.failWrite = true
    #expect(throws: VaultError.self) {
        try store.update(reason: "t") { _ in [.replace(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "lost"))] }
    }
    fake.failWrite = false
    #expect(try store.secret(entry, in: try store.existingCatalog(), reason: "t").utf8String() == "new")
    try store.update(reason: "t") { _ in [.remove(name: "XLESS_DIST_KEY"), .remove(name: "NOT_THERE")] }
    #expect(try store.existingCatalog().entries.isEmpty)
    #expect(fake.names.isEmpty)
}

@Test func aNativeStoreRefusesATakenNameAMissingOneAndTheAppleSession() throws {
    let store = NativeSecretStore(items: FakeNativeStore())
    try store.update(reason: "t") { _ in [.add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "a"))] }
    let taken = #expect(throws: VaultError.self) {
        try store.update(reason: "t") { _ in [.add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "b"))] }
    }
    #expect(taken?.kind == .entryExists)
    let missing = #expect(throws: VaultError.self) {
        try store.update(reason: "t") { _ in [.replace(name: "NOPE", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "b"))] }
    }
    #expect(missing?.kind == .noEntry)
    let session = #expect(throws: VaultError.self) {
        try store.update(reason: "t") { _ in
            [.add(name: SecretEnvironment.savedSession, kind: .appleSession, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "cookie"))]
        }
    }
    #expect(session?.cause.contains("Apple ID session") == true)
}

@Test func aNativeStoreListsOnlyXlessNamesAndOnceUntilItChanges() throws {
    let fake = FakeNativeStore()
    fake.set("../escape", description: #"{"kind":"generic"}"#, value: "x")
    fake.set("XLESS_DIST_KEY", description: #"{"kind":"signing-key","teamID":"ABCDE12345"}"#, value: "pem")
    let store = NativeSecretStore(items: fake)
    #expect(try store.existingCatalog().entries.map(\.name) == ["XLESS_DIST_KEY"])
    #expect(try store.catalog()?.entries.first?.metadata.teamID == "ABCDE12345")
    #expect(fake.listedCount == 1)
    try store.update(reason: "t") { _ in [] }
    _ = try store.existingCatalog()
    #expect(fake.listedCount == 3) // the update's own list, then afresh
}

@Test func anItemWhoseDescriptionXlessCannotReadIsAnErrorThatSaysHowToRemoveIt() throws {
    let fake = FakeNativeStore()
    fake.set("XLESS_DIST_KEY", description: "not json", value: "pem")
    let error = #expect(throws: VaultError.self) { try NativeSecretStore(items: fake).existingCatalog() }
    #expect(error?.cause.contains("XLESS_DIST_KEY") == true)
    #expect(error?.fix.contains("remove it with the fake's own tool (XLESS_DIST_KEY)") == true)
    #expect(error?.cause.contains("pem") == false)
}

@Test func anEntryGoneSinceTheListIsNoEntry() throws {
    let fake = FakeNativeStore()
    fake.set("XLESS_DIST_KEY", description: #"{"kind":"signing-key"}"#, value: "pem")
    let store = NativeSecretStore(items: fake)
    let catalog = try store.existingCatalog()
    try fake.remove("XLESS_DIST_KEY")
    let error = #expect(throws: VaultError.self) { try store.secret(catalog.entries[0], in: catalog, reason: "signing") }
    #expect(error?.kind == .noEntry)
    #expect(error?.cause.contains("signing") == true)
}

@Test func theNativeProbeStoresReadsBackAndRemovesOncePerProcess() throws {
    let fake = FakeNativeStore()
    let store = NativeSecretStore(items: fake)
    try store.probeWrites(reason: "creating a key")
    try store.probeWrites(reason: "creating a key")
    #expect(fake.writes == 1)
    #expect(fake.names.isEmpty)
}

@Test func aNativeProbeThatCannotWriteStopsBeforeAnythingIsCreated() throws {
    let fake = FakeNativeStore()
    fake.failWrite = true
    let error = #expect(throws: VaultError.self) { try NativeSecretStore(items: fake).probeWrites(reason: "creating a key") }
    #expect(error?.kind == .nativeStore)
    #expect(error?.cause.contains("creating a key") == true)
    #expect(error?.fix.contains("nothing was created") == true)
    #expect(fake.names.isEmpty)
}

@Test func aNativeProbeThatReadsBackAnotherValueFailsAndRemovesItsEntry() throws {
    let fake = FakeNativeStore()
    fake.readBack = Array("mangled".utf8)
    let error = #expect(throws: VaultError.self) { try NativeSecretStore(items: fake).probeWrites(reason: "creating a key") }
    #expect(error?.cause.contains("another value") == true)
    #expect(fake.names.isEmpty)
}

@Test func aNativeProbeThatCannotRemoveNamesItsLeftover() throws {
    let fake = FakeNativeStore()
    fake.failRemove = true
    let error = #expect(throws: VaultError.self) { try NativeSecretStore(items: fake).probeWrites(reason: "creating a key") }
    let leftover = try #require(fake.names.first)
    #expect(leftover.hasPrefix("xless-store-probe."))
    #expect(error?.fix.contains("xless secrets rm \(leftover)") == true)
}

@Test func aNativeStoreWritesUnderTheVaultsWritersLock() throws {
    let temp = try TempStore()
    defer { temp.cleanup() }
    let fake = FakeNativeStore()
    let store = NativeSecretStore(items: fake, lock: temp.location)
    try store.update(reason: "t") { _ in [.add(name: "A", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "a"))] }
    #expect(FileManager.default.fileExists(atPath: temp.location.directory.appendingPathComponent("lock").path))
    #expect(!temp.location.fileExists)
}

@Test func theKeychainIsOnAMacOnly() throws {
    #if os(Linux)
    let temp = try TempStore()
    defer { temp.cleanup() }
    let config = temp.root.appendingPathComponent("config/xless/config.yml")
    try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("secrets:\n  backend: keychain\n".utf8).write(to: config)
    let env = ["XDG_CONFIG_HOME": temp.root.appendingPathComponent("config").path, "HOME": temp.root.path]
    let error = #expect(throws: VaultError.self) { try ConfiguredSecretStore.load(env: env, cache: nil, prompter: { nil }) }
    #expect(error?.kind == .unsupportedByBackend)
    #expect(error?.fix.contains("backend: vault") == true)
    #endif
}

@Test func theStatusOfANativeStoreNamesItAndCountsItsEntries() throws {
    let fake = FakeNativeStore()
    fake.set("XLESS_DIST_KEY", description: #"{"kind":"signing-key"}"#, value: "pem")
    let store = NativeSecretStore(items: fake)
    let text = VaultReport.status(native: store, catalog: try store.existingCatalog())
    #expect(text.contains("Store:    the fake keychain, secrets.backend keychain"))
    #expect(text.contains("Entries:  1"))
    #expect(!text.contains("pem"))
}
