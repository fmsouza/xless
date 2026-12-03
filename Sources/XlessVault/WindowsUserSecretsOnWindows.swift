#if os(Windows)
import CXlessWindows
import Foundation
import XlessCore

/// Windows' DPAPI and Credential Manager, through CXlessWindows (credentials.c): what `DPAPIStore` keeps its key with.
/// A value is never on a command line, in the environment or in a file in clear; what Windows hands over is zeroed when
/// it is given back.
struct WindowsUserSecretsOnWindows: WindowsUserSecrets {
    func protect(_ secret: SecretBytes, entropy: Data, description: String) throws -> Data {
        var out: UnsafeMutableRawPointer?
        var length = 0
        let code = secret.withUnsafeBytes { bytes in
            entropy.withUnsafeBytes { extra in
                description.withCString(encodedAs: UTF16.self) {
                    xless_dpapi_protect(bytes.baseAddress, bytes.count, extra.baseAddress, extra.count, $0, &out, &length)
                }
            }
        }
        guard code == 0 else { throw Self.failure("CryptProtectData", code) }
        defer { xless_secret_free(out, length) }
        guard let out else { return Data() }
        return Data(bytes: out, count: length)
    }

    func unprotect(_ sealed: Data, entropy: Data) throws -> SecretBytes {
        var out: UnsafeMutableRawPointer?
        var length = 0
        let code = sealed.withUnsafeBytes { bytes in
            entropy.withUnsafeBytes { extra in
                xless_dpapi_unprotect(bytes.baseAddress, bytes.count, extra.baseAddress, extra.count, &out, &length)
            }
        }
        guard code == 0 else { throw Self.failure("CryptUnprotectData", code) }
        defer { xless_secret_free(out, length) } // zeroed: the copy below is the only one left
        guard let out else { return SecretBytes(count: 0) }
        return SecretBytes(copying: UnsafeRawBufferPointer(start: out, count: length))
    }

    func readCredential(_ target: String) throws -> WindowsCredential? {
        var user = [UInt16](repeating: 0, count: 1024)
        var out: UnsafeMutableRawPointer?
        var length = 0
        let code = target.withCString(encodedAs: UTF16.self) { target in
            user.withUnsafeMutableBufferPointer { xless_credential_read(target, $0.baseAddress, $0.count, &out, &length) }
        }
        if code == WindowsSystemError.notFound { return nil }
        guard code == 0 else { throw Self.failure("CredReadW", code) }
        defer { xless_secret_free(out, length) }
        let name = String(decoding: user.prefix { $0 != 0 }, as: UTF16.self)
        return WindowsCredential(user: name, blob: out.map { Data(bytes: $0, count: length) } ?? Data())
    }

    func writeCredential(_ target: String, _ credential: WindowsCredential, comment: String) throws {
        let code = target.withCString(encodedAs: UTF16.self) { target in
            credential.user.withCString(encodedAs: UTF16.self) { user in
                comment.withCString(encodedAs: UTF16.self) { comment in
                    credential.blob.withUnsafeBytes { xless_credential_write(target, user, comment, $0.baseAddress, $0.count) }
                }
            }
        }
        guard code == 0 else { throw Self.failure("CredWriteW", code) }
    }

    func deleteCredential(_ target: String) throws {
        let code = target.withCString(encodedAs: UTF16.self) { xless_credential_delete($0) }
        guard code == 0 || code == WindowsSystemError.notFound else { throw Self.failure("CredDeleteW", code) }
    }

    static func failure(_ call: String, _ code: UInt32) -> WindowsSystemError {
        WindowsSystemError(call: call, code: code, text: WindowsError.text(code))
    }
}
#endif
