import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

private let display = ["DISPLAY": ":0"]

private func store(_ fake: FakeSecretService, collection: String? = nil, allowPlain: Bool = false, env: [String: String] = display) -> SecretServiceStore {
    SecretServiceStore(collection: collection, allowPlain: allowPlain, env: env, connect: { FakeDBusLink(fake) }, callTimeout: 0.2, promptTimeout: 0.2)
}

private let ascMetadata = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234", created: Date(timeIntervalSince1970: 1_700_000_000), role: "APP_MANAGER")

@Test func theSecretServiceKeepsEveryKindAsTheHelperDoesAndGivesItBack() throws {
    let fake = FakeSecretService()
    let secrets = NativeSecretStore(items: store(fake))
    #expect(try secrets.existingCatalog().entries.isEmpty)
    let p8 = "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n"
    let big = (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31) } // more than secret-tool's 8 KiB, and binary
    try secrets.update(reason: "importing") { _ in
        [.add(name: "ASC_KEY_P8@ABCDE12345", kind: .ascAPIKey, metadata: ascMetadata, secret: SecretBytes(utf8: p8)),
         .add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "CERT1", certificateType: "DISTRIBUTION"), secret: SecretBytes(utf8: "pem")),
         .add(name: "XLESS_APNS_KEY", kind: .authKey, metadata: VaultEntry.Metadata(keyID: "K1", services: "apns"), secret: SecretBytes(utf8: "p8")),
         .add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "hunter2\n")),
         .add(name: "XLESS_WEBHOOK_SECRET.1", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(copying: big))]
    }
    let catalog = try NativeSecretStore(items: store(fake)).existingCatalog() // another process
    #expect(catalog.entries.map(\.name).sorted() == ["ASC_KEY_P8@ABCDE12345", "XLESS_APNS_KEY", "XLESS_DEMO_PASSWORD", "XLESS_DIST_KEY", "XLESS_WEBHOOK_SECRET.1"])
    let asc = try #require(catalog.entry(named: "ASC_KEY_P8@ABCDE12345"))
    #expect(asc.kind == .ascAPIKey)
    #expect(asc.metadata == ascMetadata)
    #expect(catalog.entry(named: "XLESS_DIST_KEY")?.metadata.certificateType == "DISTRIBUTION")
    #expect(try secrets.secret(asc, in: catalog, reason: "test").utf8String() == p8)
    #expect(try secrets.secret(catalog.entry(named: "XLESS_WEBHOOK_SECRET.1")!, in: catalog, reason: "test") == SecretBytes(copying: big))
    // The secret-tool helper's attributes and label: either reads what the other wrote.
    let item = try #require(fake.allItems.first { $0.attributes["xless-name"] == "XLESS_DIST_KEY" })
    #expect(item.attributes == ["application": "xless", "xless-name": "XLESS_DIST_KEY"])
    #expect(item.label == #"xless XLESS_DIST_KEY {"certificateID":"CERT1","certificateType":"DISTRIBUTION","kind":"signing-key"}"#)
    #expect(item.collection.hasSuffix("/collection/login"))
    // Encrypted on the bus: no value passed in clear, either way.
    #expect(!fake.wire.isEmpty)
    #expect(!fake.wire.contains(Array(p8.utf8)))
    #expect(!fake.wire.contains(Array("hunter2\n".utf8)))
}

@Test func anItemTheSecretToolHelperWroteIsReadAsItIs() throws {
    let fake = FakeSecretService()
    fake.addItem(label: #"xless XLESS_DIST_KEY {"kind":"signing-key","teamID":"ABCDE12345"}"#, attributes: ["application": "xless", "xless-name": "XLESS_DIST_KEY"], secret: "pem")
    fake.addItem(label: "Chrome Safe Storage", attributes: ["application": "chrome"], secret: "not ours")
    fake.addItem(label: #"xless ../escape {"kind":"generic"}"#, attributes: ["application": "xless", "xless-name": "../escape"], secret: "x")
    let secrets = NativeSecretStore(items: store(fake))
    let catalog = try secrets.existingCatalog()
    #expect(catalog.entries.map(\.name) == ["XLESS_DIST_KEY"])
    #expect(catalog.entries[0].kind == .signingKey)
    #expect(catalog.entries[0].metadata.teamID == "ABCDE12345")
    #expect(try secrets.secret(catalog.entries[0], in: catalog, reason: "signing").utf8String() == "pem")
}

@Test func aReplaceChangesTheItemInPlaceAndARemoveTakesItAway() throws {
    let fake = FakeSecretService()
    let secrets = NativeSecretStore(items: store(fake))
    try secrets.update(reason: "t") { _ in [.add(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "old"))] }
    try secrets.update(reason: "t") { _ in
        [.replace(name: "XLESS_DIST_KEY", kind: .signingKey, metadata: VaultEntry.Metadata(certificateID: "C2"), secret: SecretBytes(utf8: "new"))]
    }
    #expect(fake.allItems.count == 1)
    let catalog = try secrets.existingCatalog()
    #expect(catalog.entries[0].metadata.certificateID == "C2")
    #expect(try secrets.secret(catalog.entries[0], in: catalog, reason: "t").utf8String() == "new")
    try secrets.update(reason: "t") { _ in [.remove(name: "XLESS_DIST_KEY")] }
    #expect(fake.allItems.isEmpty)
    #expect(try store(fake).value(of: "XLESS_DIST_KEY") == nil)
}

@Test func anItemWhoseLabelXlessCannotReadSaysHowToRemoveIt() throws {
    let fake = FakeSecretService()
    fake.addItem(label: "my own label", attributes: ["application": "xless", "xless-name": "XLESS_DIST_KEY"], secret: "pem")
    let error = #expect(throws: VaultError.self) { try NativeSecretStore(items: store(fake)).existingCatalog() }
    #expect(error?.fix.contains("secret-tool clear application xless xless-name XLESS_DIST_KEY") == true)
    #expect(error?.description.contains("pem") == false)
}

@Test func theSecretServiceProbePassesAndLeavesNothing() throws {
    let fake = FakeSecretService()
    try NativeSecretStore(items: store(fake)).probeWrites(reason: "creating a key")
    #expect(fake.allItems.isEmpty)
}

@Test func aLockedCollectionIsUnlockedThroughTheKeyringsOwnPrompt() throws {
    let fake = FakeSecretService(defaultLocked: true)
    fake.addItem(label: #"xless XLESS_DEMO_PASSWORD {"kind":"password"}"#, attributes: ["application": "xless", "xless-name": "XLESS_DEMO_PASSWORD"], secret: "pw")
    #expect(try store(fake).items().map(\.name) == ["XLESS_DEMO_PASSWORD"])
    #expect(!fake.isLocked())
    #expect(fake.calls.contains("Unlock"))
    #expect(fake.calls.contains("Prompt"))
}

@Test func aDismissedPromptIsAnErrorThatSaysSo() throws {
    let fake = FakeSecretService(defaultLocked: true)
    fake.dismiss = true
    let error = #expect(throws: VaultError.self) { try store(fake).items() }
    #expect(error?.kind == .nativeStore)
    #expect(error?.cause.contains("dismissed") == true)
    #expect(fake.isLocked())
}

@Test func aLockedCollectionWithNoInputStopsWithoutAPrompt() throws {
    let fake = FakeSecretService(defaultLocked: true)
    let error = InputGate.$forced.withValue(true) { #expect(throws: VaultError.self) { try store(fake).items() } }
    #expect(error?.kind == .inputNeeded)
    #expect(error?.stageError(.config).stage == .input)
    #expect(!fake.calls.contains("Prompt"))
    // Unlocked, nothing is asked: --no-input works.
    fake.setLocked(false)
    #expect(try InputGate.$forced.withValue(true) { try store(fake).items() }.isEmpty)
}

@Test func aLockedCollectionWithNoDisplayStopsWithoutAPrompt() throws {
    let fake = FakeSecretService(defaultLocked: true)
    let error = #expect(throws: VaultError.self) { try store(fake, env: [:]).items() }
    #expect(error?.kind == .inputNeeded)
    #expect(error?.cause.contains("no display") == true)
    #expect(!fake.calls.contains("Prompt"))
}

@Test func noSecretServiceOnTheBusIsAnErrorThatNamesTheVault() throws {
    let fake = FakeSecretService()
    fake.owned = false
    let error = #expect(throws: VaultError.self) { try store(fake).items() }
    #expect(error?.kind == .nativeStore)
    #expect(error?.cause.contains("org.freedesktop.secrets") == true)
    #expect(error?.fix.contains("backend: vault") == true)
}

@Test func noSessionBusIsAnErrorThatNamesTheVault() throws {
    let secrets = SecretServiceStore(collection: nil, allowPlain: false, env: [:], connect: { throw DBusError(.noBus, "DBUS_SESSION_BUS_ADDRESS is not set") })
    let error = #expect(throws: VaultError.self) { try secrets.items() }
    #expect(error?.cause.contains("no session bus") == true)
    #expect(error?.fix.contains("backend: vault") == true)
}

@Test func aSecretServiceThatDoesNotAnswerTimesOut() throws {
    let fake = FakeSecretService()
    fake.hangs = true
    let error = #expect(throws: VaultError.self) { try store(fake).items() }
    #expect(error?.kind == .nativeStore)
    #expect(error?.cause.contains("did not answer") == true)
}

@Test func aPlainSessionIsUsedOnlyWhenConfigAllowsIt() throws {
    let fake = FakeSecretService()
    fake.supportsDH = false
    let error = #expect(throws: VaultError.self) { try store(fake).items() }
    #expect(error?.fix.contains("allow-plain: true") == true)
    let plain = NativeSecretStore(items: store(fake, allowPlain: true))
    try plain.update(reason: "t") { _ in [.add(name: "XLESS_DEMO_PASSWORD", kind: .password, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "hunter2"))] }
    #expect(fake.wire.contains(Array("hunter2".utf8)))
}

@Test func theCollectionIsTheDefaultOneOrOneNamedByAliasOrLabel() throws {
    let fake = FakeSecretService()
    fake.addCollection(label: "Work")
    try NativeSecretStore(items: store(fake, collection: "Work")).update(reason: "t") { _ in
        [.add(name: "A", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "a"))]
    }
    try NativeSecretStore(items: store(fake, collection: "session")).update(reason: "t") { _ in
        [.add(name: "B", kind: .generic, metadata: VaultEntry.Metadata(), secret: SecretBytes(utf8: "b"))]
    }
    #expect(fake.allItems.map(\.collection).sorted() == ["/org/freedesktop/secrets/collection/session", "/org/freedesktop/secrets/collection/work"])
    #expect(try store(fake).items().isEmpty)
    #expect(store(fake, collection: "Work").place.contains("Work"))
    let missing = #expect(throws: VaultError.self) { try store(fake, collection: "Nope").items() }
    #expect(missing?.cause.contains("Nope") == true)
    fake.removeAlias("default")
    let noDefault = #expect(throws: VaultError.self) { try store(fake).items() }
    #expect(noDefault?.cause.contains("default collection") == true)
}

@Test func configYmlChoosesTheSecretServiceOnLinuxOnly() throws {
    let temp = try TempStore()
    defer { temp.cleanup() }
    let config = temp.root.appendingPathComponent("config/xless/config.yml")
    try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("secrets:\n  backend: secret-service\n  collection: Work\n".utf8).write(to: config)
    let env = ["XDG_CONFIG_HOME": temp.root.appendingPathComponent("config").path, "HOME": temp.root.path]
    #if os(Linux)
    guard case .native(let native) = try ConfiguredSecretStore.load(env: env, cache: nil, prompter: { nil }) else {
        Issue.record("not the Secret Service")
        return
    }
    #expect(native.items.backend == "secret-service")
    #expect(native.place == "the Secret Service's collection Work")
    #elseif os(macOS)
    let error = #expect(throws: VaultError.self) { try ConfiguredSecretStore.load(env: env, cache: nil, prompter: { nil }) }
    #expect(error?.kind == .unsupportedByBackend)
    #expect(error?.fix.contains("backend: vault") == true)
    #endif
}

@Test func theSecretServiceSaysHowItIsUnlockedAndWhereItsPasswordIsChanged() {
    let secrets = store(FakeSecretService())
    #expect(secrets.backend == "secret-service")
    #expect(secrets.unlocking.contains("keyring"))
    #expect(secrets.passwordChange.contains("Seahorse"))
    #expect(secrets.howToRemove("XLESS_DIST_KEY").contains("secret-tool clear application xless xless-name XLESS_DIST_KEY"))
}
