import Crypto
import Foundation
import XlessCore

/// A credential of Windows' Credential Manager, as `DPAPIStore` keeps one: generic, of this user, on this computer.
public struct WindowsCredential: Sendable, Equatable {
    /// Its user name: the ID of the store whose key it holds.
    public var user: String
    /// Its blob: the store's key, sealed by DPAPI.
    public var blob: Data

    public init(user: String, blob: Data) {
        self.user = user
        self.blob = blob
    }
}

/// A Windows call that failed: which, its error code, and Windows' own words for it (never a value).
public struct WindowsSystemError: Error, Sendable, Equatable, CustomStringConvertible {
    public let call: String
    public let code: UInt32
    public let text: String

    public init(call: String, code: UInt32, text: String) {
        self.call = call
        self.code = code
        self.text = text
    }

    public var description: String { "\(call): \(text) (\(code))" }

    static let fileNotFound: UInt32 = 2, pathNotFound: UInt32 = 3, accessDenied: UInt32 = 5, invalidData: UInt32 = 13
    static let notFound: UInt32 = 1168            // ERROR_NOT_FOUND
    static let noSuchLogonSession: UInt32 = 1312  // ERROR_NO_SUCH_LOGON_SESSION
    static let badData: UInt32 = 0x8009_0005      // NTE_BAD_DATA
    static let badKeyState: UInt32 = 0x8009_000B  // NTE_BAD_KEY_STATE
}

/// What `DPAPIStore` asks Windows for, behind this so that tests have a fake (`WindowsUserSecretsOnWindows` is Windows').
/// Every failure is a `WindowsSystemError`.
public protocol WindowsUserSecrets: Sendable {
    /// `secret` sealed by DPAPI for this user (CryptProtectData, no UI), with `entropy`.
    func protect(_ secret: SecretBytes, entropy: Data, description: String) throws -> Data
    /// What `protect` sealed with the same `entropy` (CryptUnprotectData, no UI).
    func unprotect(_ sealed: Data, entropy: Data) throws -> SecretBytes
    /// The generic credential `target` (CredReadW); nil when there is none.
    func readCredential(_ target: String) throws -> WindowsCredential?
    /// Writes the generic credential `target`, kept on this computer (CredWriteW, CRED_PERSIST_LOCAL_MACHINE); one that
    /// is there is replaced.
    func writeCredential(_ target: String, _ credential: WindowsCredential, comment: String) throws
    /// Removes `target` (CredDeleteW); nothing when there is none.
    func deleteCredential(_ target: String) throws
}

/// The secrets of `secrets: { backend: windows }`: xless's own file, its key sealed by Windows for the user.
///
/// The file, `secrets-windows.vault` beside the vault's (`VaultLocation.windowsStore`, as private as the vault's), holds the
/// entries sealed as the vault seals them (`VaultCrypto`: AES-256-GCM, the name, kind and metadata authenticated with the
/// secret) under a random 256-bit key. That key is sealed by DPAPI for the user, with the store's ID as entropy, and kept
/// as one generic item of Windows' Credential Manager, `xless:vault-data-key`, whose user name is the store's ID: it shows
/// in Credential Manager and can be removed there, and no entry is ever too large for an item. Nothing is asked: Windows
/// opens the key for the user who is signed in. The key is unsealed for each read or write and not kept.
///
/// The store is made by its first write (`xless secrets init`'s test write). What does not belong together is refused,
/// never repaired or replaced: a file without its key, a key without its file, a key of another store.
public final class DPAPIStore: NativeCredentialStore, @unchecked Sendable {
    /// The Credential Manager item of the store's key.
    public static let target = "xless:vault-data-key"

    public let backend = "windows"
    let system: any WindowsUserSecrets
    let store: VaultStore
    let target: String

    /// - Parameter target: another item than `xless:vault-data-key` (tests on Windows).
    public init(system: any WindowsUserSecrets, location: VaultLocation, target: String = DPAPIStore.target) {
        self.system = system
        store = VaultStore(location: location)
        self.target = target
    }

    public var place: String { "the store \(store.location.file.path) (its key in Windows Credential Manager)" }

    public var unlocking: String {
        "Windows unseals its key for your account while you are signed in; nothing is asked, and nothing is held between commands"
    }

    public var passwordChange: String {
        "its key is sealed by Windows for your account, and goes with your Windows password: change that as usual (Ctrl+Alt+Del); a password an administrator resets loses the key, so `xless secrets export` the keys before that"
    }

    static func entropy(id: String) -> Data { Data("xless-vault-data-key/1\u{0}\(id)".utf8) }

    // MARK: NativeCredentialStore

    public func items() throws -> [NativeItem] {
        guard let file = try read() else { return [] }
        return file.entries.map { NativeItem(name: $0.name, description: HelperLabel(kind: $0.kind, metadata: $0.metadata).encoded()) }
    }

    public func value(of name: String) throws -> SecretBytes? {
        guard let file = try read(), let entry = file.entry(named: name) else { return nil }
        return try open(entry, key: try dataKey(for: file))
    }

    public func write(_ name: String, description: String, value: SecretBytes) throws {
        guard let label = HelperLabel.decode(description) else {
            throw VaultError(.invalidInput, "the description of \(name) is not one xless writes", fix: "re-run; this is a bug of xless if it stays")
        }
        try store.location.createDirectory()
        try store.withLock {
            if var file = try read() {
                try file.requireWritable(path: store.location.file.path)
                let key = try dataKey(for: file)
                file.put(try VaultCrypto.seal(name: name, kind: label.kind, metadata: label.metadata, secret: value, dataKey: key))
                try store.write(data: try file.encoded())
            } else {
                try create { file, key in
                    file.put(try VaultCrypto.seal(name: name, kind: label.kind, metadata: label.metadata, secret: value, dataKey: key))
                }
            }
        }
    }

    public func remove(_ name: String) throws {
        guard try store.location.checkDirectory() else { return }
        try store.withLock {
            guard var file = try read(), file.entry(named: name) != nil else { return }
            try file.requireWritable(path: store.location.file.path)
            file.entries.removeAll { $0.name == name }
            try store.write(data: try file.encoded())
        }
    }

    public func howToRemove(_ name: String) -> String {
        "remove it with `xless secrets rm \(name)` (it is an entry of \(store.location.file.path))"
    }

    /// The entry's kind and metadata, as the file has them now, must be `description`'s, and open with its secret.
    public func authenticate(_ name: String, description: String) throws {
        guard let file = try read(), let entry = file.entry(named: name) else {
            throw VaultError(.noEntry, "\(place) no longer has \(name)", fix: "see the names with `xless secrets list`")
        }
        guard HelperLabel.decode(description) == HelperLabel(kind: entry.kind, metadata: entry.metadata) else {
            throw VaultError(.tampered, "the entry \(name) of \(store.location.file.path) changed while this command ran", fix: "re-run the command")
        }
        try open(entry, key: try dataKey(for: file)).wipe()
    }

    // MARK: The file and the key

    private func read() throws -> DPAPIStoreFile? {
        try store.readData().map { try DPAPIStoreFile.decode($0, path: store.location.file.path) }
    }

    private func open(_ entry: VaultEntry, key: SymmetricKey) throws -> SecretBytes {
        do { return try VaultCrypto.open(entry, dataKey: key) } catch let e as VaultError where e.kind == .tampered {
            throw DPAPIStoreFile.tampered("entry \(entry.name)", path: store.location.file.path)
        }
    }

    /// A new store, with what `fill` puts in it: a new key, kept in Credential Manager first, then the file (and the key
    /// removed again when the file cannot be written). Called with the lock held, when there is no file.
    private func create(_ fill: (inout DPAPIStoreFile, SymmetricKey) throws -> Void) throws {
        SecretScope.enter() // before the key is in memory
        if let found = try call("read the item \(target) of", { try system.readCredential(target) }) {
            throw VaultError(.nativeStore, "Windows Credential Manager has \(target), the key of the store \(found.user), but there is no \(store.location.file.path) for it: xless does not replace it, or that store's secrets would be lost",
                             fix: "put that store's file back, or, if it is gone for good, remove \(target) in Credential Manager (Control Panel, Credential Manager, Windows Credentials) and run again")
        }
        let key = SymmetricKey(size: .bits256)
        let id = UUID().uuidString.lowercased()
        var file = DPAPIStoreFile(id: id, keyCheck: Data())
        guard let check = try AES.GCM.seal(Data(), using: key, authenticating: file.keyCheckAssociatedData).combined else {
            throw VaultError(.io, "cannot seal a secret", fix: "re-run")
        }
        file.keyCheck = check
        try fill(&file, key)
        let raw = VaultCrypto.keyBytes(key)
        defer { raw.wipe() }
        let sealed = try call("seal the key of", { try system.protect(raw, entropy: Self.entropy(id: id), description: "xless secret store key") })
        try call("keep the key of", {
            try system.writeCredential(target, WindowsCredential(user: id, blob: sealed),
                                       comment: "xless: the key of the secret store \(store.location.fileName), sealed for your account")
        })
        do { try store.write(data: try file.encoded()) } catch {
            try? system.deleteCredential(target)
            throw error
        }
    }

    /// The store's key, from Credential Manager, unsealed and checked against `file`.
    private func dataKey(for file: DPAPIStoreFile) throws -> SymmetricKey {
        SecretScope.enter() // before the key is in memory
        let path = store.location.file.path
        let vault = "or keep the secrets in xless's own encrypted store (`secrets: { backend: vault }` in \(UserConfig.file().path)) and import them again"
        guard let credential = try call("read the key of", { try system.readCredential(target) }) else {
            throw VaultError(.nativeStore, "Windows Credential Manager has no \(target), the key of \(path): it was removed, or this is another Windows account or computer, and the entries cannot be opened",
                             fix: "sign in as the Windows user who made the store; if the key is gone, move \(path) aside and import the keys again (\(vault))")
        }
        guard credential.user == file.id else {
            throw VaultError(.nativeStore, "\(target) in Windows Credential Manager is the key of the store \(credential.user), not of \(path) (store \(file.id))",
                             fix: "put back the file of the store \(credential.user), or move \(path) aside and import the keys again; remove \(target) in Credential Manager only if its store is gone for good")
        }
        let raw = try call("unseal the key of", { try system.unprotect(credential.blob, entropy: Self.entropy(id: file.id)) })
        defer { raw.wipe() }
        let key = raw.withUnsafeBytes { SymmetricKey(data: $0) }
        guard raw.count == 32, let box = try? AES.GCM.SealedBox(combined: file.keyCheck),
              (try? AES.GCM.open(box, using: key, authenticating: file.keyCheckAssociatedData)) != nil
        else {
            throw VaultError(.nativeStore, "\(target) in Windows Credential Manager holds a key that is not the key of \(path)",
                             fix: "move \(path) aside and import the keys again, \(vault)")
        }
        return key
    }

    /// `body`, a Windows failure as an error that says what to do.
    private func call<T>(_ doing: String, _ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as WindowsSystemError { throw Self.failure(e, place: place, doing: doing) }
    }

    /// What went wrong, and what to do: never a silent fallback to another store, never a value.
    static func failure(_ e: WindowsSystemError, place: String, doing: String) -> VaultError {
        let vault = "or keep the secrets in xless's own encrypted store (`secrets: { backend: vault }` in \(UserConfig.file().path))"
        let what = "xless could not \(doing) \(place)"
        switch e.code {
        case WindowsSystemError.noSuchLogonSession:
            return VaultError(.nativeStore, "\(what): this logon session has no credentials of a user who signed in (a network logon, as over OpenSSH, or a service or task that runs without your password) (\(e.call))",
                              fix: "run xless in a session where you signed in to Windows (at the computer, or over Remote Desktop), \(vault)")
        case WindowsSystemError.badKeyState:
            return VaultError(.nativeStore, "\(what): Windows cannot reach your account's DPAPI master key (a network logon, a roaming profile whose key is not on this computer, or a password that was reset rather than changed, which loses the key for good) (\(e.call))",
                              fix: "sign in to Windows at this computer with your password and run again; after a reset the store's secrets are lost: move the store's file aside and import the keys again, \(vault)")
        case WindowsSystemError.fileNotFound, WindowsSystemError.pathNotFound:
            return VaultError(.nativeStore, "\(what): your Windows profile is not loaded here (a service or a task without it), so DPAPI has no keys of yours (\(e.call), \(e.code))",
                              fix: "run xless in a session where you signed in to Windows, \(vault)")
        case WindowsSystemError.invalidData, WindowsSystemError.badData:
            return VaultError(.nativeStore, "\(what): the key in Credential Manager does not open for this store and account (sealed for another store or another Windows user, or altered) (\(e.call))",
                              fix: "sign in as the Windows user who made the store; else move the store's file aside, remove \(DPAPIStore.target) in Credential Manager, and import the keys again, \(vault)")
        default:
            return VaultError(.nativeStore, "\(what): \(e.call) failed: \(e.text) (\(e.code))",
                              fix: "check Credential Manager (Control Panel), \(vault)")
        }
    }
}

/// `secrets-windows.vault`: the store's ID, a check of its key, and the entries as the vault has them.
struct DPAPIStoreFile: Codable, Equatable {
    static let formatName = "xless-windows-vault"
    static let currentVersion = 1

    var format = DPAPIStoreFile.formatName
    var version = DPAPIStoreFile.currentVersion
    var id: String
    var keyCheck: Data
    var entries: [VaultEntry] = []

    init(id: String, keyCheck: Data) {
        self.id = id
        self.keyCheck = keyCheck
    }

    var keyCheckAssociatedData: Data { Data("xless-windows-vault-key-check/1\u{0}\(id)".utf8) }

    func entry(named name: String) -> VaultEntry? { entries.first { $0.name == name } }

    /// `entry` in place of the one of its name (its fields a newer xless added go: the seal covers what it knows), or added.
    mutating func put(_ entry: VaultEntry) {
        if let index = entries.firstIndex(where: { $0.name == entry.name }) { entries[index] = entry } else { entries.append(entry) }
    }

    func requireWritable(path: String) throws {
        guard version <= Self.currentVersion else { throw Self.newer(version, path: path) }
    }

    enum CodingKeys: String, CodingKey { case format, version, id, keyCheck, entries }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(String.self, forKey: .id)
        keyCheck = try c.decode(Data.self, forKey: .keyCheck)
        entries = try c.decode([VaultEntry].self, forKey: .entries)
        // Every entry is of the vault's second format or later; one that says less (pasted in, stripped) never opens.
        for i in entries.indices where entries[i].format < 2 { entries[i].format = 0 }
    }

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    static func decode(_ data: Data, path: String) throws -> DPAPIStoreFile {
        struct Probe: Decodable { var format: String?; var version: Int? }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data), probe.format == formatName, let version = probe.version, version >= 1 else {
            throw tampered("not a file of xless's Windows store", path: path)
        }
        guard version <= currentVersion else { throw newer(version, path: path) }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        do { return try d.decode(DPAPIStoreFile.self, from: data) } catch { throw tampered("malformed file", path: path) }
    }

    static func newer(_ version: Int, path: String) -> VaultError {
        VaultError(.newerFormat, "\(path) was written by a newer xless (format \(version); this xless knows \(currentVersion))",
                   fix: "upgrade xless (run the install line again: README.md#install); the store is unchanged")
    }

    static func tampered(_ what: String, path: String) -> VaultError {
        VaultError(.tampered, "\(path) failed its integrity check (\(what)): it was altered or is corrupt; nothing was read from it",
                   fix: "restore it from a backup, or move it aside and import the keys again")
    }
}
