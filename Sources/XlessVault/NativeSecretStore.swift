import Foundation
import XlessCore

/// An item of an operating system's own credential store, as xless lists it: its name and its description, never its
/// value.
public struct NativeItem: Sendable, Equatable {
    /// The entry's name (`ASC_KEY_P8@ABCDE12345`).
    public let name: String
    /// The entry's kind and metadata as compact JSON (`HelperLabel`): not secret.
    public let description: String

    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }
}

/// An operating system's own store of secrets, which xless talks to in-process (no helper program): the macOS Keychain
/// (`MacKeychain`), Windows' DPAPI with Credential Manager (`DPAPIStore`), and the Secret Service of Linux desktops
/// (`SecretServiceStore`).
///
/// It keeps named items, each with a value and a description that is not secret, and only xless's own (the
/// implementation marks them, say with a service `xless`). `NativeSecretStore` makes a `SecretStore` of it: names,
/// kinds and metadata, the writers' lock, the test write before a key Apple offers once. An implementation keeps values
/// off command lines, out of the environment and out of files in clear, and its errors are `VaultError`s (kind
/// `.nativeStore`) that name the store and the fix, never a value.
public protocol NativeCredentialStore: Sendable {
    /// For messages: "the login keychain", "the keychain /…/xless.keychain-db".
    var place: String { get }
    /// The backend's name in config.yml (`secrets.backend`) and in `xless auth status --json` ("keychain").
    var backend: String { get }
    /// xless's items: names and descriptions, without reading a value and without asking anything that can be avoided.
    func items() throws -> [NativeItem]
    /// The value of `name`; nil when there is no such item.
    func value(of name: String) throws -> SecretBytes?
    /// Keeps `value` under `name` with `description`: a new item, or the one there was changed in place (never removed
    /// first, so a failure leaves the old value).
    func write(_ name: String, description: String, value: SecretBytes) throws
    /// Removes `name`; nothing when there is none.
    func remove(_ name: String) throws
    /// How to remove the item `name` by hand (for an error about an item xless cannot use).
    func howToRemove(_ name: String) -> String
    /// Makes sure that `description` is what was stored with the value of `name`, before its IDs are used on their own
    /// (`SecretStore.authenticate`): for a store that keeps descriptions itself, as xless's file of `DPAPIStore` does.
    /// Where the system keeps them (the Keychain), nothing.
    func authenticate(_ name: String, description: String) throws
    /// Who locks and unlocks it, for `xless secrets status` ("the system locks and unlocks it itself, and asks when it must").
    var unlocking: String { get }
    /// What `xless secrets passwd` says instead: where its password is changed.
    var passwordChange: String { get }
}

extension NativeCredentialStore {
    public func authenticate(_ name: String, description: String) throws {}

    public var unlocking: String { "the system locks and unlocks \(place) itself, and asks when it must" }

    public var passwordChange: String {
        "a keychain's password is the system's: the login keychain's is your login password (System Settings), another one's is changed in Keychain Access"
    }
}

/// The secrets kept by an operating system's own store (`NativeCredentialStore`), as a `SecretStore`.
///
/// Each entry is one item: its name, its value, and its kind and metadata as the description (the JSON a credential
/// helper keeps as Username, so `list` gives the whole catalog without reading a value). There is nothing to unlock:
/// the system asks for itself. An update lists, then writes and removes one item at a time, holding the vault's
/// writers' lock throughout, so two xless commands writing at once take turns; the metadata's integrity is the system
/// store's, as the secrets' are.
public final class NativeSecretStore: SecretStore, @unchecked Sendable {
    public let items: any NativeCredentialStore
    /// Where the writers' lock is (`VaultLocation.standard`); nil: no lock (tests that do not write concurrently).
    public let writersLock: VaultLocation?
    private let lock = NSLock()
    /// The last list, for the rest of the process; `update` lists afresh and drops it.
    private var listed: SecretCatalog?
    private var probed = false

    public init(items: any NativeCredentialStore, lock: VaultLocation? = nil) {
        self.items = items
        writersLock = lock
    }

    /// The name of `probeWrites`' throwaway entries (a valid entry name, so a leftover shows in `xless secrets list`).
    static let probePrefix = "xless-store-probe."

    public var place: String { items.place }
    var catalogID: String { "\(items.backend):\(items.place)" }

    // MARK: SecretStore

    public func catalog() throws -> SecretCatalog? { try existingCatalog() }

    public func existingCatalog() throws -> SecretCatalog {
        if let listed = lock.withLock({ listed }) { return listed }
        let fresh = try list()
        lock.withLock { listed = fresh }
        return fresh
    }

    /// Nothing to unlock: the system asks for itself.
    public func unlock(_ catalog: SecretCatalog, remember: SecretHold?, reason: String) throws {}

    /// The system's store keeps the description with the value; xless's own file (`DPAPIStore`) authenticates it.
    public func authenticate(_ entry: VaultEntry, in catalog: SecretCatalog, reason: String) throws {
        try items.authenticate(entry.name, description: HelperLabel(kind: entry.kind, metadata: entry.metadata).encoded())
    }

    public func secret(_ entry: VaultEntry, in catalog: SecretCatalog, reason: String) throws -> SecretBytes {
        SecretScope.enter() // before the value is in memory
        guard let secret = try items.value(of: entry.name) else {
            throw VaultError(.noEntry, "\(place) no longer has \(entry.name) (needed for \(reason))", fix: "see the names with `xless secrets list`")
        }
        return secret
    }

    public func update(reason: String, _ body: (SecretCatalog) throws -> [SecretChange]) throws {
        lock.withLock { listed = nil }
        defer { lock.withLock { listed = nil } }
        try locked {
            let current = try list()
            for change in try body(current) {
                switch change {
                case .add(let name, let kind, let metadata, let secret):
                    try requireAllowed(name: name, kind: kind)
                    guard current.entry(named: name) == nil else { throw VaultSecretStore.exists(name) }
                    try write(name, kind: kind, metadata: metadata, secret: secret)
                case .replace(let name, let kind, let metadata, let secret):
                    try requireAllowed(name: name, kind: kind)
                    guard current.entry(named: name) != nil else { throw VaultSecretStore.missing(name) }
                    try write(name, kind: kind, metadata: metadata, secret: secret)
                case .remove(let name):
                    if current.entry(named: name) != nil { try items.remove(name) }
                }
            }
        }
    }

    /// The Apple ID session, which is saved in the vault only; any value otherwise.
    public func cannotKeep(_ kind: VaultEntry.Kind, secret: SecretBytes?) -> String? {
        kind == .appleSession ? "\(place) is not given an Apple ID session" : nil
    }

    /// As in the vault; and an Apple ID session is saved in the vault only (docs/security.md#across-reboots).
    private func requireAllowed(name: String, kind: VaultEntry.Kind) throws {
        try VaultEntry.requireAllowed(name: name, kind: kind)
        guard kind != .appleSession else {
            throw VaultError(.invalidName, "\(place) is not given an Apple ID session", fix: "run without --across-reboots")
        }
    }

    /// Stores, reads back and removes a throwaway entry (`xless-store-probe.<random>`), under the writers' lock, once per
    /// process: a store that cannot keep a secret (locked with no way to ask, refused) is found before Apple creates a
    /// key it offers only once.
    public func probeWrites(reason: String) throws {
        if lock.withLock({ probed }) { return }
        // Shaped like what is stored for real: `NAME@TEAMID`, a multi-line PEM of a few hundred bytes.
        let name = Self.probePrefix + HelperSecretStore.randomHex(8) + "@XLESSPROBE"
        let value = SecretBytes(utf8: "-----BEGIN XLESS PROBE-----\n" + (0..<4).map { _ in HelperSecretStore.randomHex(32) }.joined(separator: "\n") + "\n-----END XLESS PROBE-----\n")
        defer { value.wipe() }
        func failed(_ what: String, fix: String) -> VaultError {
            VaultError(.nativeStore, "\(place) failed xless's test write (store, read back and remove a throwaway entry) before \(reason): \(what)",
                       fix: fix + "; nothing was created")
        }
        try locked {
            do {
                try write(name, kind: .generic, metadata: VaultEntry.Metadata(), secret: value)
            } catch let e as VaultError {
                try? items.remove(name) // whatever of it the store kept
                throw failed(e.cause, fix: e.fix)
            }
            let back: SecretBytes?
            do { back = try items.value(of: name) } catch let e as VaultError {
                try? items.remove(name)
                throw failed(e.cause, fix: e.fix)
            }
            defer { back?.wipe() }
            guard back == value else {
                try? items.remove(name)
                throw failed(back == nil ? "it did not have the entry it had just stored" : "it gave back another value than the one it stored",
                             fix: "keep the secrets in xless's vault (`secrets: { backend: vault }` in \(UserConfig.file().path))")
            }
            do { try items.remove(name) } catch let e as VaultError {
                throw failed("\(e.cause); it may still hold the throwaway entry \(name)",
                             fix: "remove it with `xless secrets rm \(name)` (or: \(items.howToRemove(name))) once it works")
            }
        }
        lock.withLock { probed = true }
    }

    /// `body` holding the writers' lock (none when `writersLock` is nil).
    private func locked<T>(_ body: () throws -> T) throws -> T {
        guard let writersLock else { return try body() }
        try writersLock.createDirectory()
        return try VaultStore(location: writersLock).withLock(body)
    }

    private func write(_ name: String, kind: VaultEntry.Kind, metadata: VaultEntry.Metadata, secret: SecretBytes) throws {
        try items.write(name, description: HelperLabel(kind: kind, metadata: metadata).encoded(), value: secret)
    }

    /// xless's entries: the items with an entry's name (others are left alone), the first of a name.
    func list() throws -> SecretCatalog {
        var entries: [VaultEntry] = []
        for item in try items.items() {
            guard VaultEntry.isValidName(item.name), !entries.contains(where: { $0.name == item.name }) else { continue }
            guard let decoded = HelperLabel.decode(item.description) else {
                throw VaultError(.nativeStore, "\(place) has an xless item \(item.name) with a description xless cannot read, so which team and key it is for is unknown",
                                 fix: "\(items.howToRemove(item.name)), then import the secret again")
            }
            entries.append(VaultEntry(name: item.name, kind: decoded.kind, metadata: decoded.metadata, sealed: Data()))
        }
        return SecretCatalog(id: catalogID, entries: entries)
    }
}
