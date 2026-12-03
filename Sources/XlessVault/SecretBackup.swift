import Crypto
import Foundation
import XlessCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A backup of the secret store (`xless secrets backup`): every entry, its value and every field, in one file sealed with a
/// passphrase of its own, so that it opens without the machine, the keychain or the account it came from.
///
/// The vault's format and cryptography (`VaultCrypto`): a random 256-bit data key seals each entry with AES-256-GCM, its
/// name, kind and metadata authenticated with it (`VaultEntry` format 2); the data key is wrapped under a key derived
/// from the passphrase by scrypt (`VaultKDF`), the header (format, ID, KDF) authenticated with it. The format name is
/// not the vault's, so neither file's key opens as the other. On top of the vault, a manifest authenticates what a vault does not:
/// how many entries there are, in which order, each one's seal (by its SHA-256), and when, by which xless and from which
/// backend the backup was made. An entry removed, added, swapped (from another backup) or reordered, or a changed date,
/// makes the whole backup fail to open: nothing of it is used.
///
/// The names, kinds and metadata are in clear, as in the vault (`--list` reads them without the passphrase); never a value.
public struct SecretBackup: SecretEntries, Sendable {
    public static let formatName = "xless-secrets-backup"
    /// The backup format this xless writes and the newest it reads.
    public static let currentVersion = 1
    /// The most a backup may weigh.
    static let maximumSize = 64 << 20

    /// When, by which xless and from which backend it was made, and how many entries it holds: in clear, and authenticated
    /// by the manifest.
    public struct Made: Codable, Sendable, Equatable {
        /// Whole seconds.
        public var at: Date
        /// "xless 0.12.0".
        public var by: String
        /// The backend's name (`vault`, `helper:pass`, `keychain`: `SecretsBackend.name`).
        public var from: String
        public var entries: Int
    }

    /// Where it was read from, for messages ("" when made here).
    public var path: String = ""
    public let version: Int
    /// The oldest backup format an xless must know to open it.
    public let minimumReaderVersion: Int
    /// Random; part of what the wrapped key and the manifest authenticate.
    public let id: String
    public let made: Made
    let kdf: VaultKDF
    let wrappedKey: Data
    let keyCheck: Data
    /// AES-256-GCM of nothing, under the data key, authenticating `manifestData`.
    var manifest: Data
    public let entries: [VaultEntry]

    /// "the backup /path/x.xlbackup".
    public var place: String { path.isEmpty ? "the backup" : "the backup \(path)" }

    /// A new backup of `entries`, each value read by `value` (and wiped once sealed), under `passphrase`.
    public static func make(_ entries: [VaultEntry], from: String, by: String = "xless \(XlessVersion.current)", at: Date = Date(),
                            passphrase: SecretBytes, kdf: VaultKDF = .standard(), value: (VaultEntry) throws -> SecretBytes) throws -> SecretBackup {
        let (vault, dataKey) = try VaultCrypto.newVault(passphrase: passphrase, kdf: kdf, format: formatName)
        var sealed: [VaultEntry] = []
        for entry in entries {
            let secret = try value(entry)
            defer { secret.wipe() }
            sealed.append(try VaultCrypto.seal(name: entry.name, kind: entry.kind, metadata: entry.metadata, secret: secret, dataKey: dataKey))
        }
        let made = Made(at: VaultEntry.Metadata.wholeSeconds(at), by: by, from: from, entries: sealed.count)
        var backup = SecretBackup(version: currentVersion, minimumReaderVersion: currentVersion, id: vault.id, made: made, kdf: vault.kdf,
                                  wrappedKey: vault.wrappedKey, keyCheck: vault.keyCheck, manifest: Data(), entries: sealed)
        backup.manifest = try VaultCrypto.seal(Data(), key: dataKey, aad: backup.manifestData)
        return backup
    }

    init(version: Int, minimumReaderVersion: Int, id: String, made: Made, kdf: VaultKDF, wrappedKey: Data, keyCheck: Data, manifest: Data, entries: [VaultEntry]) {
        self.version = version
        self.minimumReaderVersion = minimumReaderVersion
        self.id = id
        self.made = made
        self.kdf = kdf
        self.wrappedKey = wrappedKey
        self.keyCheck = keyCheck
        self.manifest = manifest
        self.entries = entries
    }

    /// Every value, with its entry, once everything is checked: the passphrase, the header, the manifest and every entry's
    /// seal. One that fails makes it all fail (nothing is returned). The caller wipes each `secret`.
    public func open(passphrase: SecretBytes) throws -> [SecretRecord] {
        let key = try dataKey(passphrase)
        guard let box = try? AES.GCM.SealedBox(combined: manifest), (try? AES.GCM.open(box, using: key, authenticating: manifestData)) != nil else {
            throw tampered("its list of entries, or when, by which xless or from where it was made")
        }
        var records: [SecretRecord] = []
        do {
            for entry in entries {
                do { records.append(SecretRecord(entry, secret: try VaultCrypto.open(entry, dataKey: key))) } catch let e as VaultError where e.kind == .tampered {
                    throw tampered("the entry \(entry.name)")
                }
            }
        } catch {
            for record in records { record.secret.wipe() }
            throw error
        }
        return records
    }

    static let passphrasePrompt = "Backup passphrase: "

    /// `open(passphrase:)` with the passphrase asked on `prompter` (three tries).
    public func open(asking prompter: any PassphrasePrompter) throws -> [SecretRecord] {
        try InputGate.require("the passphrase of \(place)", fix: "a backup always needs its passphrase typed: run the command in a terminal, without --no-input")
        var last: VaultError?
        for attempt in 1...VaultUnlocker.attempts {
            let passphrase = try prompter.askSecret(Self.passphrasePrompt)
            defer { passphrase.wipe() }
            do { return try open(passphrase: passphrase) } catch let e as VaultError where e.kind == .wrongPassphrase {
                last = e
                if attempt < VaultUnlocker.attempts { prompter.say("Wrong passphrase, try again.") }
            }
        }
        throw last ?? wrongPassphrase
    }

    /// The entries past their recorded expiry.
    public func expired(now: Date = Date()) -> [VaultEntry] { entries.filter { ($0.metadata.expires ?? .distantFuture) < now } }

    // MARK: Checks

    private func dataKey(_ passphrase: SecretBytes) throws -> SymmetricKey {
        let file = VaultFile(format: Self.formatName, version: VaultFile.currentVersion, minimumReaderVersion: VaultFile.currentVersion, id: id, kdf: kdf,
                             wrappedKey: wrappedKey, keyCheck: keyCheck, entries: entries)
        do { return try VaultCrypto.unwrap(file, passphrase: passphrase) } catch let e as VaultError {
            switch e.kind {
            case .wrongPassphrase: throw wrongPassphrase
            case .tampered: throw tampered("its header")
            default: throw e
            }
        }
    }

    private var wrongPassphrase: VaultError {
        VaultError(.wrongPassphrase, "wrong passphrase for \(place) (or its header was altered)",
                   fix: "type the passphrase given to `xless secrets backup` when it was made: a backup's own, not the secret store's")
    }

    private func tampered(_ what: String) -> VaultError {
        VaultError(.tampered, "\(place) failed its integrity check (\(what)): it was altered, truncated or is corrupt; nothing was read from it",
                   fix: "use another copy of the backup")
    }

    /// What the manifest authenticates: the header, `made`, and each entry's name and the SHA-256 of its seal, in order,
    /// length-prefixed so no two backups share it.
    var manifestData: Data {
        var out = Data("xless-secrets-backup-manifest/1".utf8)
        func field(_ bytes: Data) {
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(bytes)
        }
        func field(_ text: String) { field(Data(text.utf8)) }
        for text in [Self.formatName, String(version), String(minimumReaderVersion), id, String(Int64(made.at.timeIntervalSince1970)), made.by, made.from,
                     String(made.entries), String(entries.count)] { field(text) }
        for entry in entries {
            field(entry.name)
            field(Data(SHA256.hash(data: entry.sealed)))
        }
        return out
    }

    // MARK: Encoding

    enum CodingKeys: String, CodingKey { case format, version, minimumReaderVersion, id, made, kdf, wrappedKey, keyCheck, manifest, entries }

    public func encoded() throws -> Data {
        struct File: Encodable {
            let backup: SecretBackup
            func encode(to encoder: any Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(SecretBackup.formatName, forKey: .format)
                try c.encode(backup.version, forKey: .version)
                try c.encode(backup.minimumReaderVersion, forKey: .minimumReaderVersion)
                try c.encode(backup.id, forKey: .id)
                try c.encode(backup.made, forKey: .made)
                try c.encode(backup.kdf, forKey: .kdf)
                try c.encode(backup.wrappedKey, forKey: .wrappedKey)
                try c.encode(backup.keyCheck, forKey: .keyCheck)
                try c.encode(backup.manifest, forKey: .manifest)
                try c.encode(backup.entries, forKey: .entries)
            }
        }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(File(backup: self))
    }

    /// The backup in `data` (read from `path`), as far as can be told without its passphrase: its format, that this xless
    /// may open it, and that its entries are well-formed. Nothing is authenticated before `open`.
    public static func decode(_ data: Data, path: String) throws -> SecretBackup {
        let place = "the backup \(path)"
        struct Probe: Decodable { var format: String?; var version: Int?; var minimumReaderVersion: Int? }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else {
            throw VaultError(.tampered, "\(path) is not an xless backup, or it is truncated or corrupt", fix: "check the path; use another copy of the backup")
        }
        if probe.format == VaultFile.formatName {
            throw VaultError(.tampered, "\(path) is a secret store (secrets.vault), not a backup", fix: "give a file that `xless secrets backup --out` wrote")
        }
        guard probe.format == formatName, let version = probe.version, version >= 1 else {
            throw VaultError(.tampered, "\(path) is not an xless backup", fix: "give a file that `xless secrets backup --out` wrote")
        }
        let minimum = probe.minimumReaderVersion ?? version
        guard minimum <= currentVersion else {
            throw VaultError(.newerFormat, "\(place) was written by a newer xless (backup format \(minimum); this xless reads format \(currentVersion) and older)",
                             fix: "upgrade xless (run the install line again: README.md#install) to open it; the backup is unchanged")
        }
        struct File: Decodable {
            var version: Int; var minimumReaderVersion: Int; var id: String; var made: Made; var kdf: VaultKDF
            var wrappedKey: Data; var keyCheck: Data; var manifest: Data; var entries: [VaultEntry]
        }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let file = try? d.decode(File.self, from: data) else {
            throw VaultError(.tampered, "\(place) is truncated or corrupt (it does not read as a backup); nothing was read from it", fix: "use another copy of the backup")
        }
        var entries = file.entries
        // Every entry is sealed with every field (format 2); one that says otherwise never opens.
        for i in entries.indices where entries[i].format < 2 { entries[i].format = 0 }
        var backup = SecretBackup(version: file.version, minimumReaderVersion: file.minimumReaderVersion, id: file.id, made: file.made, kdf: file.kdf,
                                  wrappedKey: file.wrappedKey, keyCheck: file.keyCheck, manifest: file.manifest, entries: entries)
        backup.path = path
        let names = entries.map(\.name)
        guard names.allSatisfy(VaultEntry.isValidName), Set(names).count == names.count, file.made.entries == entries.count else {
            throw backup.tampered("its list of entries")
        }
        return backup
    }
}

/// Making a backup of a store, and putting one back.
public enum SecretBackups {
    /// What `backUp` made, and what it left out (why).
    public struct Outcome: Sendable {
        public let backup: SecretBackup
        public let skipped: [(name: String, why: String)]
    }

    static let sessionWhy = "the saved Apple ID session is short-lived and tied to this machine: it is not backed up (sign in again with `xless auth login`)"

    /// What a backup of `catalog` holds: `names` (each must be there; empty: every entry) but the saved Apple ID session
    /// and the test entries xless may have left.
    public static func select(_ catalog: some SecretEntries, names: [String], place: String) throws -> (entries: [VaultEntry], skipped: [(name: String, why: String)]) {
        if let missing = names.first(where: { catalog.entry(named: $0) == nil }) {
            throw VaultError(.noEntry, "\(place) has no entry \(missing); nothing was backed up", fix: "see its entries with `xless secrets list`")
        }
        var entries: [VaultEntry] = [], skipped: [(name: String, why: String)] = []
        for entry in catalog.entries where names.isEmpty || names.contains(entry.name) {
            if entry.kind == .appleSession || entry.name == SecretEnvironment.savedSession {
                skipped.append((entry.name, sessionWhy))
            } else if SecretMigration.testPrefixes.contains(where: { entry.name.hasPrefix($0) }) {
                skipped.append((entry.name, "a test entry an earlier xless command left behind (remove it with `xless secrets rm \(entry.name)`)"))
            } else {
                entries.append(entry)
            }
        }
        return (entries, skipped)
    }

    /// A backup of `store` (`names`, empty: every entry). In this order: the entries listed and the names checked (nothing
    /// asked); the store unlocked; the backup's passphrase asked (`passphrase`); each value read, sealed and wiped.
    /// - Parameter from: the backend's name, recorded in the backup.
    public static func backUp(_ store: any SecretStore, names: [String], from: String, kdf: VaultKDF = .standard(), at: Date = Date(),
                              passphrase: () throws -> SecretBytes) throws -> Outcome {
        let catalog = try store.existingCatalog()
        let (entries, skipped) = try select(catalog, names: names, place: store.place)
        guard !entries.isEmpty else {
            throw VaultError(.noEntry, "\(store.place) holds nothing to back up\(skipped.isEmpty ? "" : " (\(skipped.map(\.name).joined(separator: ", ")) left out)"); no file was written",
                             fix: "see its entries with `xless secrets list`")
        }
        let reason = "backing up the secrets"
        try store.unlock(catalog, remember: nil, reason: reason)
        let typed = try passphrase()
        defer { typed.wipe() }
        let backup = try SecretBackup.make(entries, from: from, at: at, passphrase: typed, kdf: kdf) { try store.secret($0, in: catalog, reason: reason) }
        return Outcome(backup: backup, skipped: skipped)
    }
}

/// `xless secrets restore`: a backup's entries put into a store with `SecretTransfer.copy` (its conflict rules and read-back
/// check). Nothing is written before the whole backup has opened, every seal checked.
public struct SecretRestore {
    public let backup: SecretBackup
    public let target: any SecretStore

    public init(backup: SecretBackup, target: any SecretStore) {
        self.backup = backup
        self.target = target
    }

    /// What `run` would do, from the names alone (the target is listed, nothing asked of it).
    public func plan(names: [String]) throws -> [SecretMigration.Planned] {
        try plan(names, target: try target.existingCatalog())
    }

    private func plan(_ names: [String], target catalog: SecretCatalog) throws -> [SecretMigration.Planned] {
        if let missing = names.first(where: { backup.entry(named: $0) == nil }) {
            throw VaultError(.noEntry, "\(backup.place) has no entry \(missing); nothing was restored",
                             fix: "see what it holds with `xless secrets backup --list \(backup.path.isEmpty ? "<file>" : ShellWord.quoted(backup.path))`")
        }
        return backup.entries.filter { names.isEmpty || names.contains($0.name) }.map { entry in
            if entry.kind == .appleSession || entry.name == SecretEnvironment.savedSession { return .init(entry: entry, step: .skip(SecretBackups.sessionWhy)) }
            if let why = target.cannotKeep(entry.kind, secret: nil) { return .init(entry: entry, step: .skip(why)) }
            return .init(entry: entry, step: catalog.entry(named: entry.name) == nil ? .copy : .inTarget)
        }
    }

    /// Restores `names` (empty: every entry). In this order: the target listed (it must exist) and the names checked; the
    /// backup opened with its passphrase (`prompter`) and every seal checked; the target unlocked and test-written; the
    /// entries copied and read back (`SecretTransfer.copy`).
    public func run(names: [String], replace: Bool, prompter: any PassphrasePrompter) throws -> SecretMigration.Report {
        let catalog = try target.existingCatalog()
        let planned = try plan(names, target: catalog)
        var report = SecretMigration.Report()
        var selected: Set<String> = []
        for item in planned {
            if case .skip(let why) = item.step { report.skipped.append((item.entry.name, why)) } else { selected.insert(item.entry.name) }
        }
        guard !selected.isEmpty else { return report }
        try catalog.requireWritable()
        let opened = try backup.open(asking: prompter)
        defer { for record in opened { record.secret.wipe() } }
        let records = opened.filter { selected.contains($0.name) }
        let reason = "restoring secrets from \(backup.place)"
        try target.unlock(catalog, remember: nil, reason: reason)
        try target.probeWrites(reason: reason)
        let outcomes = try SecretTransfer.copy(records, into: target, replace: replace, reason: reason)
        report.outcomes = zip(records, outcomes).map { ($0.name, $1) }
        return report
    }
}

/// The backup's file: a new one, written whole, mode 0600 (on Windows an access list naming only the user), never over
/// anything (`O_EXCL`), never through a link.
public enum SecretBackupFile {
    /// Creates `path` with `data`; nothing is left of it when it could not be written whole.
    public static func create(_ path: String, _ data: Data) throws {
        #if os(Windows)
        do { try PrivateFile.create(path, data) } catch let refusal as PrivateFile.Refusal {
            if refusal.kind == .exists { throw alreadyThere(path) }
            throw VaultError(.io, refusal.cause, fix: refusal.fix)
        }
        #else
        let fd = open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if errno == EEXIST { throw alreadyThere(path) }
            throw VaultError(.io, "cannot create \(path): \(String(cString: strerror(errno)))", fix: "check the path and its directory's permissions")
        }
        var ok = fchmod(fd, 0o600) == 0
        if ok {
            ok = data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 { if errno == EINTR { continue }; return false }
                    off += n
                }
                return true
            }
        }
        ok = ok && fsync(fd) == 0
        let why = String(cString: strerror(errno))
        ok = close(fd) == 0 && ok
        guard ok else {
            unlink(path)
            throw VaultError(.io, "could not write \(path): \(why); nothing was left of it", fix: "check disk space and permissions")
        }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        let dfd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if dfd >= 0 {
            _ = fsync(dfd)
            close(dfd)
        }
        #endif
    }

    /// Whether there is anything at `path` (a link, even a dangling one, counts): `--out` is refused before anything is asked.
    public static func exists(_ path: String) -> Bool {
        #if os(Windows)
        PrivateFile.exists(path)
        #else
        var st = stat()
        return lstat(path, &st) == 0
        #endif
    }

    /// The refusal of a file that is there.
    public static func alreadyThere(_ path: String) -> VaultError {
        VaultError(.io, "\(path) already exists (or is a link): a backup is never written over anything", fix: "choose another path for --out")
    }

    /// The file's bytes: a regular file of at most `SecretBackup.maximumSize`.
    public static func read(_ path: String) throws -> Data {
        let limit = SecretBackup.maximumSize
        #if os(Windows)
        do { return try InputFile.read(path, limit: limit) } catch let refusal as PrivateFile.Refusal {
            throw VaultError(.io, refusal.cause, fix: "check the path of the backup")
        }
        #else
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw VaultError(.io, "cannot open \(path): \(String(cString: strerror(errno)))", fix: "check the path of the backup") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw VaultError(.io, "\(path) is not a regular file", fix: "check the path of the backup")
        }
        guard Int(st.st_size) <= limit else { throw VaultError(.io, "\(path) is larger than \(limit >> 20) MiB: not a backup", fix: "check the path of the backup") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let n = buffer.withUnsafeMutableBytes { posixRead(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw VaultError(.io, "cannot read \(path): \(String(cString: strerror(errno)))", fix: "check the disk")
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
            guard data.count <= limit else { throw VaultError(.io, "\(path) is larger than \(limit >> 20) MiB: not a backup", fix: "check the path of the backup") }
        }
        return data
        #endif
    }
}

#if !os(Windows)
// `read` is shadowed by `SecretBackupFile.read` inside the type.
@inline(__always) private func posixRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int { read(fd, buf, count) }
#endif
