import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

// `xless secrets backup` and `restore` (`SecretBackup`, `SecretBackups`, `SecretRestore`): an archive made from each backend
// (`MigrateStore`, SecretMigrationTests.swift) and restored into each, every kind with every field; what a tampered, truncated,
// newer or wrongly unlocked archive does (nothing restored); and the file itself.

private let backupPassphrase = "a backup's own passphrase"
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

/// The archive of `store` (every entry, or `names`), as bytes of its file.
private func backUp(_ store: MigrateStore, names: [String] = [], passphrase: String = backupPassphrase) throws -> (Data, SecretBackups.Outcome) {
    let made = try SecretBackups.backUp(store.store, names: names, from: store.backend.description, kdf: testKDF(),
                                        passphrase: { SecretBytes(utf8: passphrase) })
    return (try made.backup.encoded(), made)
}

private func restore(_ data: Data, into target: MigrateStore, names: [String] = [], replace: Bool = false,
                     passphrases: [String] = [backupPassphrase]) throws -> (SecretMigration.Report, ScriptedPrompter) {
    let prompter = ScriptedPrompter(passphrases)
    let backup = try SecretBackup.decode(data, path: "test.xlbackup")
    return (try SecretRestore(backup: backup, target: target.store).run(names: names, replace: replace, prompter: prompter), prompter)
}

@Test(arguments: MigrateBackend.available)
func everyKindRoundTripsWithItsMetadataFromAndToEveryBackend(from: MigrateBackend) throws {
    let source = try MigrateStore(from)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let (data, made) = try backUp(source)
    #expect(made.skipped.isEmpty)
    let backup = try SecretBackup.decode(data, path: "b")
    #expect(backup.made.entries == everyKind().count)
    #expect(backup.made.from == from.description)
    #expect(backup.made.by == "xless \(XlessVersion.current)")
    #expect(backup.entries.map(\.name).sorted() == everyKind().map(\.0).sorted())
    for to in MigrateBackend.available {
        let target = try MigrateStore(to)
        defer { target.cleanup() }
        let (report, prompter) = try restore(data, into: target)
        #expect(report.isComplete, "\(from) → \(to): \(report)")
        #expect(report.outcomes.allSatisfy { $0.outcome == .copied }, "\(from) → \(to): \(report)")
        #expect(prompter.asked == 1, "\(from) → \(to): the backup's passphrase once")
        expectSame(try target.contents(), everyKind(), "\(from) → \(to)")
    }
}

@Test func anyBytesRoundTripWhereTheTargetKeepsThem() throws {
    let binary: [(String, VaultEntry.Kind, VaultEntry.Metadata, SecretBytes)] = [
        ("XLESS_WEBHOOK_SECRET.BIN", .generic, VaultEntry.Metadata(), SecretBytes(copying: [0, 255, 10, 0, 0xc3])),
        ("LARGE", .generic, VaultEntry.Metadata(), SecretBytes(copying: (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })),
    ]
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill(binary)
    let (data, _) = try backUp(source)
    for to in [MigrateBackend.vault, .keychain, .windows] {
        let target = try MigrateStore(to)
        defer { target.cleanup() }
        #expect(try restore(data, into: target).0.isComplete)
        expectSame(try target.contents(), binary, "vault → \(to)")
    }
}

#if !os(Windows) && !XLESS_WINDOWS_TARGETS
@Test func aValueAHelperCannotCarryIsNotRestoredIntoIt() throws {
    let source = try MigrateStore(.vault), target = try MigrateStore(.helper)
    defer { source.cleanup(); target.cleanup() }
    try source.fill([("XLESS_WEBHOOK_SECRET.BIN", .generic, VaultEntry.Metadata(), SecretBytes(copying: [0, 255, 10])),
                     ("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "text"))])
    let (report, _) = try restore(try backUp(source).0, into: target)
    #expect(!report.isComplete)
    #expect(report.outcome(of: "XLESS_DEMO_PASSWORD") == .copied)
    guard case .cannotKeep = report.outcome(of: "XLESS_WEBHOOK_SECRET.BIN") else {
        Issue.record("\(report)")
        return
    }
    #expect(target.names == ["XLESS_DEMO_PASSWORD"])
}
#endif

@Test func theSavedSessionAndTestLeftoversAreNotBackedUp() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill([(SecretEnvironment.savedSession, .appleSession, VaultEntry.Metadata(), SecretBytes(utf8: "cookies")),
                     ("xless-store-probe.0123abcd@XLESSPROBE", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "p")),
                     ("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "text"))])
    let (data, made) = try backUp(source)
    #expect(made.skipped.map(\.name).sorted() == ["xless-store-probe.0123abcd@XLESSPROBE", SecretEnvironment.savedSession].sorted())
    #expect(made.skipped.first { $0.name == SecretEnvironment.savedSession }?.why.contains("Apple ID session") == true)
    #expect(try SecretBackup.decode(data, path: "b").entries.map(\.name) == ["XLESS_DEMO_PASSWORD"])
    #expect(!String(decoding: data, as: UTF8.self).contains("cookies"))
}

@Test func namesLimitWhatIsBackedUpAndRestoredAndAnUnknownOneIsRefusedFirst() throws {
    let source = try MigrateStore(.vault), target = try MigrateStore(.keychain)
    defer { source.cleanup(); target.cleanup() }
    try source.fill(everyKind())
    let unknown = #expect(throws: VaultError.self) { try backUp(source, names: ["NOPE"]) }
    #expect(unknown?.kind == .noEntry)
    #expect(source.prompter.asked == 0, "nothing asked before the names are checked")
    let (data, _) = try backUp(source, names: ["XLESS_DEMO_PASSWORD", "XLESS_APNS_KEY@ABCDE12345"])
    #expect(try SecretBackup.decode(data, path: "b").entries.map(\.name).sorted() == ["XLESS_APNS_KEY@ABCDE12345", "XLESS_DEMO_PASSWORD"])

    let refused = #expect(throws: VaultError.self) { try restore(data, into: target, names: ["XLESS_DIST_KEY@ABCDE12345"]) }
    #expect(refused?.kind == .noEntry)
    #expect(target.native?.writes == 0)
    let (report, _) = try restore(data, into: target, names: ["XLESS_DEMO_PASSWORD"])
    #expect(report.isComplete)
    #expect(target.names == ["XLESS_DEMO_PASSWORD"])
}

@Test func anEntryTheTargetHasIsLeftUnlessIdenticalOrReplaced() throws {
    let source = try MigrateStore(.keychain), target = try MigrateStore(.vault)
    defer { source.cleanup(); target.cleanup() }
    let meta = VaultEntry.Metadata(teamID: "ABCDE12345", keyID: "K1")
    try source.fill([("SAME", .password, meta, SecretBytes(utf8: "one")), ("OTHER", .password, meta, SecretBytes(utf8: "mine")),
                     ("NEW", .generic, VaultEntry.Metadata(), SecretBytes(utf8: "new"))])
    try target.fill([("SAME", .password, meta, SecretBytes(utf8: "one")), ("OTHER", .password, meta, SecretBytes(utf8: "theirs"))])
    let (data, _) = try backUp(source)
    let (report, _) = try restore(data, into: target)
    #expect(!report.isComplete)
    #expect(report.outcome(of: "SAME") == .same)
    #expect(report.outcome(of: "NEW") == .copied)
    #expect(report.outcome(of: "OTHER") == .conflict)
    #expect(try target.contents()["OTHER"]?.2 == Array("theirs".utf8))
    target.reopen()
    let (replaced, _) = try restore(data, into: target, replace: true)
    #expect(replaced.isComplete)
    #expect(replaced.outcome(of: "OTHER") == .replaced)
    #expect(try target.contents()["OTHER"]?.2 == Array("mine".utf8))
}

@Test func aPlanNamesWhatWouldHappenAndWritesNothing() throws {
    let source = try MigrateStore(.vault), target = try MigrateStore(.secretService)
    defer { source.cleanup(); target.cleanup() }
    try source.fill(everyKind())
    try target.fill([("XLESS_DEMO_PASSWORD", .password, VaultEntry.Metadata(), SecretBytes(utf8: "theirs"))])
    let writes = target.native!.writes
    let plan = try SecretRestore(backup: try SecretBackup.decode(try backUp(source).0, path: "b"), target: target.store).plan(names: [])
    #expect(plan.count == everyKind().count)
    #expect(plan.first { $0.entry.name == "XLESS_DEMO_PASSWORD" }?.step == .inTarget)
    #expect(plan.filter { $0.step == .copy }.count == everyKind().count - 1)
    #expect(target.native!.writes == writes)
}

@Test func theArchiveHoldsNoValueInClear() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let (data, _) = try backUp(source)
    let text = String(decoding: data, as: UTF8.self)
    for (_, _, _, secret) in everyKind() {
        let value = secret.withUnsafeBytes { Data($0) }
        #expect(data.range(of: value) == nil)
        #expect(!text.contains(value.base64EncodedString()))
    }
    #expect(!text.contains(backupPassphrase))
    #expect(text.contains("\"format\" : \"xless-secrets-backup\""))
}

// MARK: - What fails

/// The archive's JSON, changed by `change`.
private func altered(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
    var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    change(&json)
    return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
}

private func entries(_ json: [String: Any]) -> [[String: Any]] { json["entries"] as! [[String: Any]] }

/// Flips the first character of a base64 field.
private func flipped(_ base64: String) -> String {
    var chars = Array(base64)
    chars[2] = chars[2] == "A" ? "B" : "A"
    return String(chars)
}

@Test func aTamperedTruncatedOrSwappedArchiveFailsAndRestoresNothing() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let (data, _) = try backUp(source)
    let (other, _) = try backUp(source) // the same entries, another data key
    let otherEntries = entries(try JSONSerialization.jsonObject(with: other) as! [String: Any])
    let cases: [(String, Data)] = [
        ("truncated", data.prefix(data.count / 2)),
        ("one byte short", data.dropLast(2)),
        ("an entry's seal", try altered(data) { j in var e = entries(j); e[0]["sealed"] = flipped(e[0]["sealed"] as! String); j["entries"] = e }),
        ("an entry's team", try altered(data) { j in var e = entries(j); var m = e[0]["metadata"] as! [String: Any]; m["teamID"] = "ZZZZZ99999"; e[0]["metadata"] = m; j["entries"] = e }),
        ("an entry's kind", try altered(data) { j in var e = entries(j); e[3]["kind"] = "generic"; j["entries"] = e }),
        ("an entry removed", try altered(data) { j in var e = entries(j); e.removeLast(); j["entries"] = e; var m = j["made"] as! [String: Any]; m["entries"] = e.count; j["made"] = m }),
        ("entries reordered", try altered(data) { j in j["entries"] = Array(entries(j).reversed()) }),
        ("an entry of another backup", try altered(data) { j in var e = entries(j); e[1] = otherEntries[1]; j["entries"] = e }),
        ("when it was made", try altered(data) { j in var m = j["made"] as! [String: Any]; m["at"] = "2020-01-01T00:00:00Z"; j["made"] = m }),
        ("which backend", try altered(data) { j in var m = j["made"] as! [String: Any]; m["from"] = "keychain"; j["made"] = m }),
        ("which xless", try altered(data) { j in var m = j["made"] as! [String: Any]; m["by"] = "xless 9.9.9"; j["made"] = m }),
        ("the manifest", try altered(data) { j in j["manifest"] = flipped(j["manifest"] as! String) }),
        ("the archive's ID", try altered(data) { j in j["id"] = UUID().uuidString.lowercased() }),
        ("the KDF's salt", try altered(data) { j in var k = j["kdf"] as! [String: Any]; k["salt"] = flipped(k["salt"] as! String); j["kdf"] = k }),
        ("the wrapped key", try altered(data) { j in j["wrappedKey"] = flipped(j["wrappedKey"] as! String) }),
        ("a vault's format", try altered(data) { j in j["format"] = "xless-vault" }),
    ]
    for (what, bad) in cases {
        let target = try MigrateStore(.keychain)
        defer { target.cleanup() }
        let error = #expect(throws: VaultError.self, "\(what)") { try restore(bad, into: target, passphrases: Array(repeating: backupPassphrase, count: 3)) }
        #expect([.tampered, .wrongPassphrase].contains(error?.kind), "\(what): \(String(describing: error))")
        #expect(target.native?.writes == 0, "\(what): nothing written")
        #expect(target.names.isEmpty, "\(what)")
        let message = "\(String(describing: error))"
        for (_, _, _, secret) in everyKind() { #expect(!message.contains(secret.utf8String()), "\(what)") }
    }
}

@Test func aWrongPassphraseIsAskedAgainThenRefusedAndRestoresNothing() throws {
    let source = try MigrateStore(.vault), target = try MigrateStore(.vault)
    defer { source.cleanup(); target.cleanup() }
    try source.fill(everyKind())
    let (data, _) = try backUp(source)
    let error = #expect(throws: VaultError.self) { try restore(data, into: target, passphrases: ["wrong one", "wrong two", "wrong three", backupPassphrase]) }
    #expect(error?.kind == .wrongPassphrase)
    #expect(error?.cause.contains("test.xlbackup") == true)
    #expect(target.prompter.asked == 0, "the target is not unlocked")
    #expect(target.names.isEmpty)
    target.reopen()
    let (report, prompter) = try restore(data, into: target, passphrases: ["wrong one", backupPassphrase])
    #expect(report.isComplete)
    #expect(prompter.asked == 2)
    #expect(prompter.said.contains { $0.contains("try again") })
}

@Test func theStoresPassphraseDoesNotOpenABackup() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let (data, _) = try backUp(source)
    #expect(throws: VaultError.self) { try SecretBackup.decode(data, path: "b").open(passphrase: SecretBytes(utf8: "correct horse battery")) }
}

@Test func aNewerArchiveSaysToUpgradeBeforeAnythingIsAsked() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let (data, _) = try backUp(source)
    for change in [{ (j: inout [String: Any]) in j["minimumReaderVersion"] = 2 }, { j in j["version"] = 7; j["minimumReaderVersion"] = 3; j["entries"] = 12 }] {
        let error = #expect(throws: VaultError.self) { try SecretBackup.decode(try altered(data, change), path: "b") }
        #expect(error?.kind == .newerFormat)
        #expect(error?.fix.contains("upgrade xless") == true)
    }
}

@Test func aVaultFileOrAnythingElseIsNotABackup() throws {
    let temp = try TempStore()
    defer { temp.cleanup() }
    let (vault, _) = try temp.make()
    let error = #expect(throws: VaultError.self) { try SecretBackup.decode(try vault.encoded(), path: "secrets.vault") }
    #expect(error?.cause.contains("secret store") == true)
    #expect(throws: VaultError.self) { try SecretBackup.decode(Data("{}".utf8), path: "x") }
    #expect(throws: VaultError.self) { try SecretBackup.decode(Data("not json".utf8), path: "x") }
}

@Test func expiredEntriesAreNamed() throws {
    let source = try MigrateStore(.keychain)
    defer { source.cleanup() }
    try source.fill(everyKind())
    let backup = try SecretBackup.decode(try backUp(source).0, path: "b")
    #expect(backup.expired(now: day.addingTimeInterval(2000)).map(\.name) == ["XLESS_DIST_KEY@ABCDE12345"])
    #expect(backup.expired(now: day).isEmpty)
}

@Test func aStoreWithNothingToBackUpWritesNothingAndAsksNothing() throws {
    let source = try MigrateStore(.vault)
    defer { source.cleanup() }
    try source.fill([(SecretEnvironment.savedSession, .appleSession, VaultEntry.Metadata(), SecretBytes(utf8: "cookies"))])
    source.reopen()
    var asked = false
    let error = #expect(throws: VaultError.self) {
        try SecretBackups.backUp(source.store, names: [], from: "vault", kdf: testKDF()) { asked = true; return SecretBytes(utf8: backupPassphrase) }
    }
    #expect(error?.cause.contains("nothing to back up") == true)
    #expect(!asked)
    #expect(source.prompter.asked == 0)
}

@Test func anOutputPathIsSeenBeforeAnythingIsAsked() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-backup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("b").path
    #expect(!SecretBackupFile.exists(path))
    try SecretBackupFile.create(path, Data("x".utf8))
    #expect(SecretBackupFile.exists(path))
}

// MARK: - The file

#if !os(Windows)
@Test func theFileIsNewYoursAloneAndNeverReplaced() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-backup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("store.xlbackup").path
    try SecretBackupFile.create(path, Data("archive".utf8))
    #expect(try mode(path) == 0o600)
    #expect(try SecretBackupFile.read(path) == Data("archive".utf8))

    let again = #expect(throws: VaultError.self) { try SecretBackupFile.create(path, Data("other".utf8)) }
    #expect(again?.cause.contains("already exists") == true)
    #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("archive".utf8))

    let link = dir.appendingPathComponent("link").path, aim = dir.appendingPathComponent("aim").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: aim)
    #expect(throws: VaultError.self) { try SecretBackupFile.create(link, Data("x".utf8)) }
    #expect(!FileManager.default.fileExists(atPath: aim), "nothing written through the link")

    #expect(throws: VaultError.self) { try SecretBackupFile.read(dir.path) }
    #expect(throws: VaultError.self) { try SecretBackupFile.read(dir.appendingPathComponent("none").path) }
}
#endif
