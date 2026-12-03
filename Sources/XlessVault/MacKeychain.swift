#if os(macOS)
import Foundation
import Security
import XlessCore

/// The macOS Keychain as a `NativeCredentialStore` (`secrets: { backend: keychain }`): the login keychain, or the
/// keychain file `secrets.keychain` names. Security.framework in this process: no helper, no `security` tool, so a value
/// is never on a command line.
///
/// One generic-password item per entry: service `xless`, account the entry's name, label `xless <NAME>`, kind (shown by
/// Keychain Access) `xless secret`, and the entry's kind and metadata as JSON in the item's generic attribute, which a
/// list reads without reading a value and without a prompt.
///
/// Who may read an item: what the system gives a new item, only the program that made it. For an xless that is signed
/// ad hoc that is the hash of that one build: `security`, another program, and another xless (an upgrade, or one put in
/// its place) are asked by the system first. Any program of the user can still run that same xless, which the system
/// then answers without asking (docs/security.md#with-the-macos-keychain).
final class MacKeychain: NativeCredentialStore, @unchecked Sendable {
    static let service = "xless"

    let backend = "keychain"
    let place: String
    /// The keychain file's path; nil for the login keychain.
    let path: String?
    private let keychain: SecKeychain

    init(path: String?) throws {
        let place = path.map { "the keychain \($0)" } ?? "the login keychain"
        self.path = path
        self.place = place
        guard let file = path ?? MacKeychain.loginKeychain() else {
            throw MacKeychain.failure(errSecNoSuchKeychain, place: place, path: path, doing: "open it")
        }
        var opened: SecKeychain?
        // Deprecated, and still the only way to name a keychain file (the data protection keychain needs entitlements
        // that an ad-hoc-signed program cannot have: docs/security.md#with-the-macos-keychain).
        let status = SecKeychainOpen(file, &opened)
        guard status == errSecSuccess, let opened else { throw MacKeychain.failure(status, place: place, path: path, doing: "open it") }
        // SecKeychainOpen succeeds for a file that is not there; asking its status does not.
        var state = SecKeychainStatus()
        let checked = SecKeychainGetStatus(opened, &state)
        guard checked == errSecSuccess else { throw MacKeychain.failure(checked, place: place, path: path, doing: "open it") }
        keychain = opened
    }

    /// The login keychain's file: `Library/Keychains/login.keychain-db` in the user's home directory (from the user
    /// database, not `HOME`).
    static func loginKeychain() -> String? {
        guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Keychains/login.keychain-db").path
    }

    /// The query for xless's items of this keychain.
    private func query(_ more: [CFString: Any]) -> CFDictionary {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.service, kSecMatchSearchList: [keychain]]
        query.merge(more) { $1 }
        return query as CFDictionary
    }

    func items() throws -> [NativeItem] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]), &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw failure(status, doing: "list xless's items") }
        guard let rows = result as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let name = row[kSecAttrAccount as String] as? String else { return nil }
            let description = (row[kSecAttrGeneric as String] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return NativeItem(name: name, description: description)
        }
    }

    func value(of name: String) throws -> SecretBytes? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query([kSecAttrAccount: name, kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true]), &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status, doing: "read \(name)") }
        guard let result, CFGetTypeID(result) == CFDataGetTypeID() else { throw failure(errSecDecode, doing: "read \(name)") }
        let data = unsafeBitCast(result, to: CFData.self)
        let length = CFDataGetLength(data)
        guard length > 0, let bytes = CFDataGetBytePtr(data) else { return SecretBytes(count: 0) }
        let secret = SecretBytes(copying: UnsafeBufferPointer(start: bytes, count: length))
        // The copy Security.framework made for this process is heap memory that only this function refers to.
        SecretBytes.zero(UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(mutating: bytes), count: length))
        return secret
    }

    func write(_ name: String, description: String, value: SecretBytes) throws {
        guard let data = NSMutableData(length: value.count) else { throw failure(errSecAllocate, doing: "store \(name)") }
        defer { data.resetBytes(in: NSRange(location: 0, length: data.length)) }
        value.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { data.replaceBytes(in: NSRange(location: 0, length: bytes.count), withBytes: base) }
        }
        let attributes: [CFString: Any] = [
            kSecValueData: data, kSecAttrLabel: "xless \(name)", kSecAttrDescription: "xless secret", kSecAttrGeneric: Data(description.utf8),
        ]
        if try item(name) != nil {
            // Changed in place: the old value stays when this fails. The match names this keychain (kSecMatchSearchList),
            // not the user's search list.
            let status = SecItemUpdate(query([kSecAttrAccount: name]), attributes as CFDictionary)
            guard status == errSecSuccess else { throw failure(status, doing: "store \(name)") }
        } else {
            var add = attributes
            add[kSecClass] = kSecClassGenericPassword
            add[kSecAttrService] = Self.service
            add[kSecAttrAccount] = name
            add[kSecUseKeychain] = keychain
            // No kSecAttrAccess: the system's default for a new item trusts this program only.
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw failure(status, doing: "store \(name)") }
        }
    }

    func remove(_ name: String) throws {
        guard let item = try item(name) else { return }
        let status = SecKeychainItemDelete(item)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status, doing: "remove \(name)") }
    }

    func howToRemove(_ name: String) -> String {
        "remove it in Keychain Access (the item xless \(name)), or with `security delete-generic-password -s \(Self.service) -a \(name)\(path.map { " '\($0)'" } ?? "")`"
    }

    /// The item of `name`, without its value; nil when there is none.
    private func item(_ name: String) throws -> SecKeychainItem? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query([kSecAttrAccount: name, kSecMatchLimit: kSecMatchLimitOne, kSecReturnRef: true]), &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status, doing: "find \(name)") }
        guard let result, CFGetTypeID(result) == SecKeychainItemGetTypeID() else { throw failure(errSecDecode, doing: "find \(name)") }
        return unsafeBitCast(result, to: SecKeychainItem.self)
    }

    private func failure(_ status: OSStatus, doing: String) -> VaultError {
        Self.failure(status, place: place, path: path, doing: doing)
    }

    /// What went wrong, and what to do: never a silent fallback to another store.
    static func failure(_ status: OSStatus, place: String, path: String?, doing: String) -> VaultError {
        let vault = "or keep the secrets in xless's own encrypted store (`secrets: { backend: vault }` in \(UserConfig.file().path))"
        let unlock = "`security unlock-keychain\(path.map { " '\($0)'" } ?? "")`"
        switch status {
        case errSecNoSuchKeychain:
            return VaultError(.nativeStore, path == nil ? "there is no login keychain here (as over ssh, without a session of yours on this Mac)" : "\(place) is not there",
                              fix: path == nil ? "run xless in a session where you are logged in on the Mac, \(vault)"
                                               : "create it (`security create-keychain '\(path ?? "")'`) or name another in secrets.keychain, \(vault)")
        case errSecInteractionNotAllowed:
            return VaultError(.nativeStore, "\(place) is locked, and the system cannot ask for it here (no window: over ssh, say) to \(doing)",
                              fix: "unlock it first with \(unlock), \(vault)")
        case errSecAuthFailed, errSecUserCanceled:
            return VaultError(.nativeStore, "\(place) was not unlocked, or xless was not allowed, to \(doing)",
                              fix: "run again and allow it when the system asks (it may ask for your login password), or unlock it with \(unlock); \(vault)")
        default:
            let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
            return VaultError(.nativeStore, "\(place) failed to \(doing): \(message) (\(status))",
                              fix: "check it in Keychain Access, or unlock it with \(unlock); \(vault)")
        }
    }
}
#endif
