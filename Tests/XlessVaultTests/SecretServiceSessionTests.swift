import Crypto
import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

private func bytes(_ key: SymmetricKey) -> [UInt8] { key.withUnsafeBytes { Array($0) } }

@Test func bothSidesOfTheKeyExchangeAgree() throws {
    let client = SecretServiceDH(), service = SecretServiceDH()
    #expect(client.publicKey.count <= 128)
    #expect(client.publicKey != service.publicKey)
    let mine = try client.sharedKey(peer: service.publicKey), theirs = try service.sharedKey(peer: client.publicKey)
    #expect(bytes(mine) == bytes(theirs))
    #expect(bytes(mine).count == 16)
}

/// As libsecret and GNOME Keyring derive it: the shared number as 128 big-endian bytes (zeros in front), then
/// HKDF-SHA256 with no salt and no info, 16 bytes.
@Test func theSharedSecretIsPaddedTo128BytesBeforeHKDF() throws {
    let exponentOne = SecretServiceDH(privateKey: [1]) // the shared number is then the peer's public key itself
    let shared = try exponentOne.sharedKey(peer: [0x01, 0x00])
    let padded = [UInt8](repeating: 0, count: 126) + [0x01, 0x00]
    let expected = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: padded), salt: [UInt8](), info: [UInt8](), outputByteCount: 16)
    #expect(bytes(shared) == bytes(expected))
    // The public key is sent without leading zeros, as libsecret sends it.
    #expect(exponentOne.publicKey == [2])
}

@Test func aPeerKeyOutOfRangeIsRefused() {
    let dh = SecretServiceDH()
    #expect(throws: DBusError.self) { try dh.sharedKey(peer: []) }
    #expect(throws: DBusError.self) { try dh.sharedKey(peer: [1]) }
    #expect(throws: DBusError.self) { try dh.sharedKey(peer: [UInt8](repeating: 0xff, count: 128)) }
    #expect(throws: DBusError.self) { try dh.sharedKey(peer: [UInt8](repeating: 0x11, count: 129)) }
}

@Test func anAESSessionSealsWithAFreshIVAndOpensWhatItSealed() throws {
    let cipher = SecretServiceCipher.aes(SymmetricKey(size: .bits128))
    let value = SecretBytes(copying: (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let first = try cipher.seal(value), second = try cipher.seal(value)
    #expect(first.parameters.count == 16)
    #expect(first.parameters != second.parameters)
    #expect(first.value.count % 16 == 0)
    #expect(first.value.count > value.count)
    #expect(try cipher.open(parameters: first.parameters, value: first.value) == value)
    #expect(throws: DBusError.self) { try cipher.open(parameters: [1, 2, 3], value: first.value) }
    #expect(throws: DBusError.self) { try cipher.open(parameters: first.parameters, value: Array(first.value.dropLast(3))) }
}

@Test func aPlainSessionPassesTheValueAsItIs() throws {
    let sealed = try SecretServiceCipher.plain.seal(SecretBytes(utf8: "hunter2"))
    #expect(sealed.parameters.isEmpty)
    #expect(sealed.value == Array("hunter2".utf8))
    #expect(try SecretServiceCipher.plain.open(parameters: [], value: Array("x".utf8)).utf8String() == "x")
}
