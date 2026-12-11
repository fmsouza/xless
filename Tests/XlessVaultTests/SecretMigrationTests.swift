import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

// `SecretMigration` and `SecretTransfer` (`xless secrets migrate`) against a fake of each backend: the vault (a real one in
// a temporary directory), the system stores (`FakeNativeStore` as the Keychain, Windows' store and the Secret Service) and,
// where a shell runs, a credential helper (a script keeping its credentials in files).

/// Which backend a test store stands for.
enum MigrateBackend: CustomStringConvertible, CaseIterable, Sendable {
    case vault, keychain, windows, secretService, helper

    static var available: [MigrateBackend] {
        #if os(Windows) || XLESS_WINDOWS_TARGETS
        [.vault, .keychain, .windows, .secretService]
        #else
        allCases
        #endif
    }

    var description: String {
        switch self {
        case .vault: "vault"
        case .keychain: "keychain"
        case .windows: "windows"
        case .secretService: "secret-service"
        case .helper: "helper"
        }
    }
}

/// A store of one backend, and what it is made of, removed by `cleanup`.
final class MigrateStore {
    let backend: MigrateBackend
    /// The object a migration is given (`reopen` makes a new one, as a new process would have).
    private(set) var store: any SecretStore
    /// What `store` asked (the vault's passphrase).
    private(set) var prompter = MigrateStore.passphrases()
    let native: FakeNativeStore?
    /// Windows' side of the windows backend.
    private let windows: FakeWindows
    private let temp: TempStore?
    private let helper: CredentialHelper?
    private let root: URL?

    static func passphrases() -> ScriptedPrompter { ScriptedPrompter(Array(repeating: "correct horse battery", count: 20)) }

    init(_ backend: MigrateBackend) throws {
        self.backend = backend
        var temp: TempStore?, native: FakeNativeStore?, helper: CredentialHelper?, root: URL?
        let windows = FakeWindows()
        switch backend {
        case .vault:
            let made = try TempStore()
            try made.make()
            temp = made
        case .keychain, .secretService:
            native = FakeNativeStore(backend: backend.description)
        case .windows:
            temp = try TempStore() // the real store's file, with Windows' DPAPI and Credential Manager in memory
        case .helper:
            #if os(Windows) || XLESS_WINDOWS_TARGETS
            throw VaultError(.unsupportedByBackend, "no helper script on Windows", fix: "-")
            #else
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-migrate-\(UUID().uuidString)")
            let bin = dir.appendingPathComponent("bin"), home = dir.appendingPathComponent("home")
            for d in [bin, home] {
                try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try ExecutableFile.write("#!/bin/sh\n\(fileHelper)\n", to: bin.appendingPathComponent("xless-credential-files"), mode: 0o755, stage: .config)
            helper = try CredentialHelper.find(name: "files", env: ["PATH": "\(bin.path):/usr/bin:/bin", "HOME": home.path])
            root = dir
            #endif
        }
        self.temp = temp
        self.native = native
        self.windows = windows
        self.helper = helper
        self.root = root
        let first = Self.passphrases()
        prompter = first
        store = Self.make(backend, temp: temp, native: native, windows: windows, helper: helper, prompter: first)
    }

    private static func make(_ backend: MigrateBackend, temp: TempStore?, native: FakeNativeStore?, windows: FakeWindows, helper: CredentialHelper?,
                             prompter: ScriptedPrompter) -> any SecretStore {
        switch backend {
        case .vault: VaultSecretStore(store: temp!.store, cache: nil, prompter: { prompter })
        case .keychain, .secretService: NativeSecretStore(items: native!)
        case .windows: NativeSecretStore(items: DPAPIStore(system: windows, location: temp!.location.windowsStore))
        case .helper: HelperSecretStore(helper: helper!)
        }
    }

    /// A new object on the same store.
    func fresh(_ prompter: ScriptedPrompter) -> any SecretStore {
        Self.make(backend, temp: temp, native: native, windows: windows, helper: helper, prompter: prompter)
    }

    func reopen() {
        prompter = Self.passphrases()
        store = fresh(prompter)
    }

    func cleanup() {
        temp?.cleanup()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func fill(_ records: [(String, VaultEntry.Kind, VaultEntry.Metadata, SecretBytes)]) throws {
        let store = fresh(Self.passphrases())
        try store.unlock(try store.existingCatalog(), remember: nil, reason: "test")
        try store.update(reason: "test") { _ in records.map { .add(name: $0.0, kind: $0.1, metadata: $0.2, secret: $0.3) } }
    }

    /// name → (kind, metadata, value as bytes), read through a new object.
    func contents() throws -> [String: (VaultEntry.Kind, VaultEntry.Metadata, [UInt8])] {
        let store = fresh(Self.passphrases())
        let catalog = try store.existingCatalog()
        var out: [String: (VaultEntry.Kind, VaultEntry.Metadata, [UInt8])] = [:]
        for entry in catalog.entries {
            let value = try store.secret(entry, in: catalog, reason: "test")
            out[entry.name] = (entry.kind, entry.metadata, value.withUnsafeBytes { Array($0) })
        }
        return out
    }

    var names: [String] { ((try? contents()) ?? [:]).keys.sorted() }
}

/// A helper keeping each credential as its `store` JSON in $HOME/creds/ (what `get` prints back).
private let fileHelper = #"""
mkdir -p "$HOME/creds"
key() { printf '%s' "$1" | tr -c 'A-Za-z0-9._@-' '_'; }
case "$1" in
store)
  json=$(cat)
  url=$(printf '%s' "$json" | sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p')
  printf '%s' "$json" > "$HOME/creds/$(key "$url")" ;;
get)
  url=$(cat)
  f="$HOME/creds/$(key "$url")"
  if [ -f "$f" ]; then cat "$f"; else echo "credentials not found in native keychain"; exit 1; fi ;;
erase)
  url=$(cat)
  rm -f "$HOME/creds/$(key "$url")" ;;
list)
  printf '{'
  sep=''
  for f in "$HOME"/creds/*; do
    [ -f "$f" ] || continue
    url=$(sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p' "$f")
    user=$(sed -n 's/.*"Username":"\(.*\)","Secret":".*/\1/p' "$f")
    printf '%s"%s":"%s"' "$sep" "$url" "$user"
    sep=','
  done
  printf '}' ;;
*) exit 2 ;;
esac
"""#

private let day = Date(timeIntervalSince1970: 1_700_000_000)

/// One entry of every kind people keep, with every field set somewhere; text values (what a helper can carry).
private func everyKind() -> [(String, VaultEntry.Kind, VaultEntry.Metadata, SecretBytes)] {
    [("ASC_KEY_P8@ABCDE12345", .ascAPIKey,
      VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "2X9R4HXF34", issuerID: "69a6de7e-1234-47e3-e053-5b8c7c11a4d1", created: day,
                          expires: day.addingTimeInterval(86_400 * 365), role: "ADMIN,FINANCE"),
      SecretBytes(utf8: "-----BEGIN PRIVATE KEY-----\nMIG\"quote\\back/slash\té\n-----END PRIVATE KEY-----\n")),
     ("XLESS_DIST_KEY@ABCDE12345", .signingKey,
      VaultEntry.Metadata(teamID: "ABCDE12345", certificateID: "CERT123", created: day, expires: day.addingTimeInterval(1000), certificateType: "DISTRIBUTION"),
      SecretBytes(utf8: "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n")),
     ("XLESS_APNS_KEY@ABCDE12345", .authKey, VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "K1", created: day, services: "apns,siwa"),
      SecretBytes(utf8: "p8 of an auth key")),
     ("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "hunter2 \"quoted\" \\ back\n")),
     ("XLESS_WEBHOOK_SECRET.W1", .generic, VaultEntry.Metadata(created: day), SecretBytes(utf8: "whsec"))]
}

private func expectSame(_ got: [String: (VaultEntry.Kind, VaultEntry.Metadata, [UInt8])],
                        _ want: [(String, VaultEntry.Kind, VaultEntry.Metadata, SecretBytes)], _ what: String) {
    #expect(got.keys.sorted() == want.map(\.0).sorted(), "\(what)")
    for (name, kind, metadata, secret) in want {
        #expect(got[name]?.0 == kind, "\(what): \(name) kind")
        #expect(got[name]?.1 == metadata, "\(what): \(name) metadata")
        #expect(got[name]?.2 == secret.withUnsafeBytes { Array($0) }, "\(what): \(name) value")
    }
}

@Test(arguments: MigrateBackend.available)
func everyPairMovesEveryKindBothWaysWithItsMetadata(from: MigrateBackend) throws {
    for to in MigrateBackend.available where to != from {
        let a = try MigrateStore(from), b = try MigrateStore(to)
        defer { a.cleanup(); b.cleanup() }
        try a.fill(everyKind())
        let there = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
        #expect(there.isComplete, "\(from) → \(to): \(there)")
        #expect(there.removed.sorted() == everyKind().map(\.0).sorted(), "\(from) → \(to)")
        expectSame(try b.contents(), everyKind(), "\(from) → \(to)")
        #expect(try a.contents().isEmpty, "\(from) → \(to): the source is empty")
        // and back, copying: both keep it
        a.reopen(); b.reopen()
        let back = try SecretMigration(source: b.store, target: a.store).run(names: [], move: false, replace: false)
        #expect(back.isComplete && back.removed.isEmpty, "\(to) → \(from)")
        expectSame(try a.contents(), everyKind(), "\(to) → \(from)")
        expectSame(try b.contents(), everyKind(), "\(to) → \(from): the copy's source is untouched")
        // A vault on either side asked its passphrase once.
        for side in [a, b] where side.backend == .vault { #expect(side.prompter.asked <= 1, "\(from) ↔ \(to): \(side.prompter.asked) passphrases") }
    }
}

@Test func twoVaultsAreEachUnlockedOnce() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.vault)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(report.isComplete)
    #expect(a.prompter.asked == 1)
    #expect(b.prompter.asked == 1)
    expectSame(try b.contents(), everyKind(), "vault → vault")
}

@Test func anyBytesMoveWhereTheTargetKeepsThem() throws {
    let binary: [(String, VaultEntry.Kind, VaultEntry.Metadata, SecretBytes)] = [("XLESS_WEBHOOK_SECRET.BIN", .generic, VaultEntry.Metadata(), SecretBytes(copying: [0, 255, 10, 0, 0xc3]))]
    for (from, to) in [(MigrateBackend.vault, MigrateBackend.keychain), (.windows, .vault), (.secretService, .windows)] {
        let a = try MigrateStore(from), b = try MigrateStore(to)
        defer { a.cleanup(); b.cleanup() }
        try a.fill(binary)
        #expect(try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false).isComplete)
        expectSame(try b.contents(), binary, "\(from) → \(to)")
    }
}

#if !os(Windows) && !XLESS_WINDOWS_TARGETS
@Test func aValueAHelperCannotCarryStaysInTheSource() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.helper)
    defer { a.cleanup(); b.cleanup() }
    try a.fill([("XLESS_WEBHOOK_SECRET.BIN", .generic, VaultEntry.Metadata(), SecretBytes(copying: [0, 255, 10])),
                ("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "text"))])
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(!report.isComplete)
    #expect(report.outcome(of: "XLESS_DEMO_PASSWORD") == .copied)
    guard case .cannotKeep(let why) = report.outcome(of: "XLESS_WEBHOOK_SECRET.BIN") else {
        Issue.record("\(report)")
        return
    }
    #expect(why.contains("UTF-8"))
    #expect(a.names == ["XLESS_WEBHOOK_SECRET.BIN"])
    #expect(b.names == ["XLESS_DEMO_PASSWORD"])
}
#endif

@Test func theSavedSessionStaysInTheVaultWithANote() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.keychain)
    defer { a.cleanup(); b.cleanup() }
    try a.fill([(SecretEnvironment.savedSession, .appleSession, VaultEntry.Metadata(), SecretBytes(utf8: "cookies")),
                ("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "text"))])
    let plan = try SecretMigration(source: a.store, target: b.store).plan(names: [])
    guard case .skip(let why) = plan.first(where: { $0.entry.name == SecretEnvironment.savedSession })?.step else {
        Issue.record("\(plan)")
        return
    }
    #expect(why.contains("Apple ID session"))
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(report.isComplete)
    #expect(report.skipped.map(\.name) == [SecretEnvironment.savedSession])
    #expect(a.names == [SecretEnvironment.savedSession])
    #expect(b.names == ["XLESS_DEMO_PASSWORD"])
}

@Test func anEntryTheTargetHasIsLeftUnlessIdentical() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.secretService)
    defer { a.cleanup(); b.cleanup() }
    let meta = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "K1")
    try a.fill([("SAME", .password, meta, SecretBytes(utf8: "one")), ("OTHER_VALUE", .password, meta, SecretBytes(utf8: "mine")),
                ("OTHER_IDS", .password, meta, SecretBytes(utf8: "x")), ("NEW", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "new"))])
    try b.fill([("SAME", .password, meta, SecretBytes(utf8: "one")), ("OTHER_VALUE", .password, meta, SecretBytes(utf8: "theirs")),
                ("OTHER_IDS", .password, VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "K2"), SecretBytes(utf8: "x"))])
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(!report.isComplete)
    #expect(report.outcome(of: "SAME") == .same)
    #expect(report.outcome(of: "NEW") == .copied)
    #expect(report.outcome(of: "OTHER_VALUE") == .conflict)
    #expect(report.outcome(of: "OTHER_IDS") == .conflict)
    #expect(report.removed.sorted() == ["NEW", "SAME"])
    #expect(a.names == ["OTHER_IDS", "OTHER_VALUE"])
    let target = try b.contents()
    #expect(target["OTHER_VALUE"]?.2 == Array("theirs".utf8))
    #expect(target["OTHER_IDS"]?.1.keyID == "K2")
}

@Test func replaceOverwritesWhatTheTargetHadAndSaysSo() throws {
    let a = try MigrateStore(.keychain), b = try MigrateStore(.vault)
    defer { a.cleanup(); b.cleanup() }
    let meta = VaultEntry.Metadata(teamID: "ABCDE12345")
    try a.fill([("NOTE", .password, meta, SecretBytes(utf8: "mine"))])
    try b.fill([("NOTE", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "theirs"))])
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: true)
    #expect(report.isComplete)
    #expect(report.outcome(of: "NOTE") == .replaced)
    #expect(a.names.isEmpty)
    let target = try b.contents()
    #expect(target["NOTE"]?.0 == .password)
    #expect(target["NOTE"]?.1 == meta)
    #expect(target["NOTE"]?.2 == Array("mine".utf8))
}

@Test func namesLimitWhatMovesAndAnUnknownOneIsRefusedBeforeAnything() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.secretService)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    let unknown = #expect(throws: VaultError.self) {
        try SecretMigration(source: a.store, target: b.store).run(names: ["XLESS_DEMO_PASSWORD", "NOPE"], move: true, replace: false)
    }
    #expect(unknown?.kind == .noEntry)
    #expect(unknown?.cause.contains("NOPE") == true)
    #expect(a.prompter.asked == 0)
    #expect(b.native?.writes == 0)
    a.reopen()
    let report = try SecretMigration(source: a.store, target: b.store).run(names: ["XLESS_DEMO_PASSWORD"], move: true, replace: false)
    #expect(report.isComplete)
    #expect(b.names == ["XLESS_DEMO_PASSWORD"])
    #expect(a.names.count == everyKind().count - 1)
}

@Test func aPlanReadsNoValueAndAsksNothing() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.keychain)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    try b.fill([("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "other"))])
    let reads = b.native!.reads, writes = b.native!.writes
    let plan = try SecretMigration(source: a.store, target: b.store).plan(names: [])
    #expect(a.prompter.asked == 0)
    #expect(b.native!.reads == reads)
    #expect(b.native!.writes == writes)
    #expect(plan.filter { $0.step == .copy }.count == everyKind().count - 1)
    #expect(plan.first { $0.entry.name == "XLESS_DEMO_PASSWORD" }?.step == .inTarget)
}

@Test func aVaultTargetMustExistAndNothingIsAskedFirst() throws {
    let a = try MigrateStore(.vault)
    defer { a.cleanup() }
    try a.fill(everyKind())
    let none = try TempStore()
    defer { none.cleanup() }
    let asked = ScriptedPrompter(["correct horse battery"])
    let target = VaultSecretStore(store: none.store, cache: nil, prompter: { asked })
    let error = #expect(throws: VaultError.self) {
        try SecretMigration(source: a.store, target: target).run(names: [], move: true, replace: false)
    }
    #expect(error?.kind == .notInitialized)
    #expect(a.prompter.asked == 0)
    #expect(asked.asked == 0)
}

@Test(arguments: 0..<5)
func anInterruptedMoveResumesAndNeverLosesAnEntry(written: Int) throws {
    let a = try MigrateStore(.keychain), b = try MigrateStore(.secretService)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    let names = everyKind().map(\.0).sorted()
    b.native!.writesAllowed = 2 + written // the probe, the check that they are two stores, then that many entries
    #expect(throws: VaultError.self) { try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false) }
    #expect(Set(a.names).union(b.names) == Set(names), "after \(written)")
    #expect(a.names == names, "nothing is removed before every entry is checked")
    #expect(b.names.count == written)
    b.native!.writesAllowed = nil
    a.reopen(); b.reopen()
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(report.isComplete, "\(report)")
    #expect(a.names.isEmpty)
    expectSame(try b.contents(), everyKind(), "resumed after \(written)")
}

@Test func aMoveInterruptedWhileRemovingResumes() throws {
    let a = try MigrateStore(.keychain), b = try MigrateStore(.vault)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    a.native!.failRemove = true
    #expect(throws: VaultError.self) { try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false) }
    #expect(a.names.count == everyKind().count)
    expectSame(try b.contents(), everyKind(), "copied before the removal failed")
    a.native!.failRemove = false
    a.reopen(); b.reopen()
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(report.isComplete)
    #expect(Set(everyKind().map(\.0)).allSatisfy { report.outcome(of: $0) == .same })
    #expect(a.names.isEmpty)
}

@Test func twoNamesOfOneStoreAreRefusedBeforeAMove() throws {
    let shared = FakeNativeStore(backend: "secret-service")
    let source = NativeSecretStore(items: shared), target = NativeSecretStore(items: shared)
    try source.update(reason: "t") { _ in everyKind().map { .add(name: $0.0, kind: $0.1, metadata: $0.2, secret: $0.3) } }
    let error = #expect(throws: VaultError.self) {
        try SecretMigration(source: source, target: target).run(names: [], move: true, replace: false)
    }
    #expect(error?.cause.contains("same") == true)
    #expect(shared.names == everyKind().map(\.0).sorted(), "every entry is there, and no test entry is left")
    // A copy between them changes nothing.
    let copy = try SecretMigration(source: NativeSecretStore(items: shared), target: NativeSecretStore(items: shared)).run(names: [], move: false, replace: false)
    #expect(copy.isComplete)
    #expect(shared.names == everyKind().map(\.0).sorted())
}

/// A store that does what another does, but for what a test changes.
private final class Steered: SecretStore, @unchecked Sendable {
    let inner: any SecretStore
    /// Run once at the start of the next `update`.
    var beforeUpdate: (() -> Void)?
    /// Names whose value reads back other than stored.
    var mangled: Set<String> = []

    init(_ inner: any SecretStore) { self.inner = inner }

    var place: String { inner.place }
    func catalog() throws -> SecretCatalog? { try inner.catalog() }
    func existingCatalog() throws -> SecretCatalog { try inner.existingCatalog() }
    func unlock(_ catalog: SecretCatalog, remember: SecretHold?, reason: String) throws { try inner.unlock(catalog, remember: remember, reason: reason) }
    func secret(_ entry: VaultEntry, in catalog: SecretCatalog, reason: String) throws -> SecretBytes {
        mangled.contains(entry.name) ? SecretBytes(utf8: "mangled") : try inner.secret(entry, in: catalog, reason: reason)
    }
    func authenticate(_ entry: VaultEntry, in catalog: SecretCatalog, reason: String) throws { try inner.authenticate(entry, in: catalog, reason: reason) }
    func probeWrites(reason: String) throws { try inner.probeWrites(reason: reason) }
    func cannotKeep(_ kind: VaultEntry.Kind, secret: SecretBytes?) -> String? { inner.cannotKeep(kind, secret: secret) }
    func update(reason: String, _ body: (SecretCatalog) throws -> [SecretChange]) throws {
        if let hook = beforeUpdate {
            beforeUpdate = nil
            hook()
        }
        try inner.update(reason: reason, body)
    }
}

@Test func anEntryChangedInTheSourceMeanwhileIsNotRemoved() throws {
    let a = try MigrateStore(.keychain), b = try MigrateStore(.vault) // with the vault, the source's first update is the removal
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    let source = Steered(a.store)
    source.beforeUpdate = { a.native!.set("XLESS_DEMO_PASSWORD", description: HelperLabel(kind: .password, metadata: VaultEntry.Metadata()).encoded(), value: "changed") }
    let report = try SecretMigration(source: source, target: b.store).run(names: [], move: true, replace: false)
    #expect(!report.isComplete)
    #expect(report.keptInSource.map(\.name) == ["XLESS_DEMO_PASSWORD"])
    #expect(a.names == ["XLESS_DEMO_PASSWORD"])
    #expect(try a.contents()["XLESS_DEMO_PASSWORD"]?.2 == Array("changed".utf8))
}

@Test func aValueThatDoesNotReadBackIsNotRemoved() throws {
    let a = try MigrateStore(.vault), b = try MigrateStore(.keychain)
    defer { a.cleanup(); b.cleanup() }
    try a.fill(everyKind())
    let target = Steered(b.store)
    target.mangled = ["XLESS_DIST_KEY@ABCDE12345"]
    let report = try SecretMigration(source: a.store, target: target).run(names: [], move: true, replace: false)
    #expect(!report.isComplete)
    guard case .notVerified = report.outcome(of: "XLESS_DIST_KEY@ABCDE12345") else {
        Issue.record("\(report)")
        return
    }
    #expect(a.names == ["XLESS_DIST_KEY@ABCDE12345"])
}

@Test func probeLeftoversAreNotMigrated() throws {
    let a = try MigrateStore(.keychain), b = try MigrateStore(.vault)
    defer { a.cleanup(); b.cleanup() }
    try a.fill([("xless-store-probe.0123abcd@XLESSPROBE", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "p")),
                ("xless-helper-probe.0123abcd@XLESSPROBE", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "p")),
                ("NOTE", .password, VaultEntry.Metadata(), SecretBytes(utf8: "n"))])
    let report = try SecretMigration(source: a.store, target: b.store).run(names: [], move: true, replace: false)
    #expect(report.isComplete)
    #expect(b.names == ["NOTE"])
    #expect(report.skipped.count == 2)
}
