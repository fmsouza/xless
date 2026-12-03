import BigInt
import Crypto
import _CryptoExtras
import Foundation
import XlessCore

/// The Secret Service's `dh-ietf1024-sha256-aes128-cbc-pkcs7` key exchange, as libsecret and GNOME Keyring do it:
/// Diffie-Hellman in the 1024-bit MODP group of RFC 2409 (the second Oakley group, generator 2), the shared number as
/// 128 big-endian bytes (zeros in front), and HKDF-SHA256 of it with no salt and no info for a 16-byte AES key.
///
/// It keeps the secrets off the bus in clear: anything else on the session bus can see messages only if it monitors
/// it, and an eavesdropper there sees ciphertext. The private exponent lives in BigInt's memory for this process's session
/// only (never written anywhere), which xless does not zero.
struct SecretServiceDH: Sendable {
    static let algorithm = "dh-ietf1024-sha256-aes128-cbc-pkcs7"

    static let prime = BigUInt(
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD"
            + "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
            + "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF", radix: 16)!

    private let privateKey: BigUInt
    /// g^x mod p, big-endian, without leading zeros (as libsecret sends it).
    let publicKey: [UInt8]

    /// A fresh key pair: a random 1023-bit exponent.
    init() {
        var random = SystemRandomNumberGenerator()
        var bytes = (0..<128).map { _ in UInt8.random(in: 0...255, using: &random) }
        bytes[0] &= 0x7f
        bytes[127] |= 0x02 // never 0 or 1
        self.init(privateKey: bytes)
        bytes.withUnsafeMutableBytes { SecretBytes.zero($0) }
    }

    /// A key pair of a given exponent (big-endian): tests.
    init(privateKey: [UInt8]) {
        self.privateKey = BigUInt(Data(privateKey))
        publicKey = [UInt8](BigUInt(2).power(self.privateKey, modulus: Self.prime).serialize())
    }

    /// The session's AES key from the other side's public key, which must be in 2…p-2.
    func sharedKey(peer: [UInt8]) throws -> SymmetricKey {
        guard !peer.isEmpty, peer.count <= 128 else { throw DBusError(.malformed, "the Secret Service's public key has \(peer.count) bytes") }
        let other = BigUInt(Data(peer))
        guard other > 1, other < Self.prime - 1 else { throw DBusError(.malformed, "the Secret Service's public key is out of range") }
        let shared = [UInt8](other.power(privateKey, modulus: Self.prime).serialize())
        var padded = [UInt8](repeating: 0, count: 128 - shared.count) + shared
        defer { padded.withUnsafeMutableBytes { SecretBytes.zero($0) } }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: padded), salt: [UInt8](), info: [UInt8](), outputByteCount: 16)
    }
}

/// How a session's secrets travel: as they are (`plain`, only when config.yml allows it) or AES-128-CBC with PKCS#7
/// padding and a fresh IV per secret (`parameters`).
enum SecretServiceCipher {
    case plain
    case aes(SymmetricKey)

    func seal(_ secret: SecretBytes) throws -> (parameters: [UInt8], value: [UInt8]) {
        switch self {
        case .plain:
            return ([], secret.withUnsafeBytes { Array($0) })
        case .aes(let key):
            var random = SystemRandomNumberGenerator()
            let iv = (0..<16).map { _ in UInt8.random(in: 0...255, using: &random) }
            let sealed = try secret.withUnsafeBytes { try AES._CBC.encrypt($0, using: key, iv: AES._CBC.IV(ivBytes: iv)) }
            return (iv, [UInt8](sealed))
        }
    }

    func open(parameters: [UInt8], value: [UInt8]) throws -> SecretBytes {
        switch self {
        case .plain:
            return SecretBytes(copying: value)
        case .aes(let key):
            guard parameters.count == 16, !value.isEmpty, value.count % 16 == 0 else {
                throw DBusError(.malformed, "the Secret Service sent a secret of \(value.count) bytes with \(parameters.count) bytes of parameters, not AES-CBC")
            }
            do {
                var plain = try AES._CBC.decrypt(value, using: key, iv: AES._CBC.IV(ivBytes: parameters))
                return SecretBytes(wiping: &plain)
            } catch {
                throw DBusError(.malformed, "the Secret Service sent a secret that does not decrypt with the session's key")
            }
        }
    }
}
