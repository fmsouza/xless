import Foundation
import Testing
@testable import XlessCore
@testable import XlessVault

private func body(_ values: [DBusValue]) throws -> [UInt8] {
    var encoder = DBusEncoder()
    for value in values { try encoder.write(value) }
    return encoder.bytes
}

@Test func dbusValuesAreAlignedAsTheSpecificationSays() throws {
    #expect(try body([.byte(1), .uint32(2)]) == [1, 0, 0, 0, 2, 0, 0, 0])
    #expect(try body([.string("ab")]) == [2, 0, 0, 0, 0x61, 0x62, 0])
    #expect(try body([.byte(7), .structure([.byte(1)])]) == [7, 0, 0, 0, 0, 0, 0, 0, 1])
    #expect(try body([.variant(.uint32(5))]) == [1, 0x75, 0, 0, 5, 0, 0, 0])
    #expect(try body([.boolean(true)]) == [1, 0, 0, 0])
    // The length of an array counts its elements, not the padding before the first one (to 8 for a uint64).
    #expect(try body([.array("t", [.uint64(1)])]) == [8, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
    #expect(try body([.array("t", [])]) == [0, 0, 0, 0, 0, 0, 0, 0])
    #expect(try body([.bytes([9, 8])]) == [2, 0, 0, 0, 9, 8])
    #expect(try body([.signature("a{sv}")]) == [5, 0x61, 0x7b, 0x73, 0x76, 0x7d, 0])
}

@Test func dbusValuesHaveTheirSignatures() {
    #expect(DBusValue.stringDictionary(["a": "b"]).signature == "a{ss}")
    #expect(DBusValue.propertyDictionary(["Label": .string("x")]).signature == "a{sv}")
    #expect(DBusValue.structure([.objectPath("/"), .bytes([]), .bytes([]), .string("text/plain")]).signature == "(oayays)")
    #expect(DBusValue.array("o", []).signature == "ao")
}

@Test func aMessageRoundTripsInBothByteOrders() throws {
    let call = DBusMessage(kind: .methodCall, serial: 7, path: "/org/freedesktop/secrets", interface: "org.freedesktop.Secret.Service",
                           member: "OpenSession", destination: "org.freedesktop.secrets",
                           body: [.string("dh-ietf1024-sha256-aes128-cbc-pkcs7"), .variant(.bytes(Array(0..<128)))])
    for big in [false, true] {
        let bytes = try call.encoded(bigEndian: big)
        #expect(bytes[0] == (big ? UInt8(ascii: "B") : UInt8(ascii: "l")))
        #expect(try DBusMessage.length(ofHeader: Array(bytes.prefix(16))) == bytes.count)
        let back = try DBusMessage.decode(bytes)
        #expect(back == call)
        #expect(back.signature == "sv")
    }
}

@Test func nestedDictionariesAndVariantsDecode() throws {
    let reply = DBusMessage(kind: .methodReturn, serial: 3, replySerial: 9, destination: ":1.4", sender: ":1.2",
                            body: [.propertyDictionary(["Label": .string("xless A {}"), "Attributes": .stringDictionary(["application": "xless", "xless-name": "A"]),
                                                        "Locked": .boolean(false)]),
                                   .array("(oayays)", [.structure([.objectPath("/s/1"), .bytes([1]), .bytes([2, 3]), .string("text/plain")])])])
    let back = try DBusMessage.decode(try reply.encoded())
    #expect(back == reply)
    let properties = try #require(back.body[0].dictionary)
    #expect(properties["Label"]?.variant?.string == "xless A {}")
    #expect(properties["Attributes"]?.variant?.stringDictionary == ["application": "xless", "xless-name": "A"])
}

@Test func anErrorReplyCarriesItsNameAndText() throws {
    let error = DBusMessage(kind: .error, serial: 4, errorName: "org.freedesktop.DBus.Error.ServiceUnknown", replySerial: 2, body: [.string("The name is not activatable")])
    let back = try DBusMessage.decode(try error.encoded())
    #expect(back.errorName == "org.freedesktop.DBus.Error.ServiceUnknown")
    #expect(back.replySerial == 2)
    #expect(back.body.first?.string == "The name is not activatable")
}

@Test func malformedMessagesAreRefusedNotTrapped() throws {
    let good = try DBusMessage(kind: .methodReturn, serial: 1, replySerial: 1, body: [.string("hello"), .array("s", [.string("a")])]).encoded()
    // Every truncation, and every single byte changed, fails or decodes; nothing traps.
    for cut in 0..<good.count { _ = try? DBusMessage.decode(Array(good.prefix(cut))) }
    for i in 0..<good.count {
        for value: UInt8 in [0, 0x7f, 0xff] {
            var bad = good
            bad[i] = value
            _ = try? DBusMessage.decode(bad)
        }
    }
    #expect(throws: DBusError.self) { try DBusMessage.decode([0x6c, 1, 0, 1]) }
    var huge = good
    huge[4] = 0xff; huge[5] = 0xff; huge[6] = 0xff; huge[7] = 0x7f // a body of 2 GiB
    #expect(throws: DBusError.self) { try DBusMessage.length(ofHeader: Array(huge.prefix(16))) }
}

@Test func textThatIsNotUTF8IsRefused() throws {
    #expect(String(validUTF8: Array("héllo".utf8)) == "héllo")
    #expect(String(validUTF8: [UInt8]()) == "")
    for bad: [UInt8] in [[0xff], [0x68, 0xc3], [0xc0, 0xaf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80]] {
        #expect(String(validUTF8: bad) == nil)
        #expect(!String.isValidUTF8(bad))
    }
    #expect(String.isValidUTF8(Array("pem\n".utf8)))
    // A string in a message, and a path in a bus address, that are not UTF-8.
    var message = try DBusMessage(kind: .methodReturn, serial: 1, replySerial: 1, body: [.string("hello")]).encoded()
    let at = try #require(message.indices.first { message[$0...].starts(with: Array("hello".utf8)) })
    message[at + 1] = 0xff
    #expect(throws: DBusError.self) { try DBusMessage.decode(message) }
    #expect(DBusAddress.parse("unix:path=/tmp/a%ff") == [])
}

@Test func theSessionBusAddressIsReadFromTheEnvironmentOrTheRuntimeDirectory() {
    #expect(DBusAddress.parse("unix:path=/run/user/1000/bus") == [.path("/run/user/1000/bus")])
    #expect(DBusAddress.parse("unix:abstract=/tmp/dbus-AbC,guid=0123") == [.abstract("/tmp/dbus-AbC")])
    #expect(DBusAddress.parse("tcp:host=localhost,port=1;unix:path=/tmp/a%20b") == [.path("/tmp/a b")])
    #expect(DBusAddress.parse("unix:path=relative") == [])
    #expect(DBusAddress.parse("") == [])
    let set = DBusAddress.session(env: ["DBUS_SESSION_BUS_ADDRESS": "unix:path=/x/bus", "XDG_RUNTIME_DIR": "/run/user/1"], exists: { _ in true })
    #expect(set?.addresses == [.path("/x/bus")])
    let fallback = DBusAddress.session(env: ["XDG_RUNTIME_DIR": "/run/user/1"], exists: { $0 == "/run/user/1/bus" })
    #expect(fallback?.addresses == [.path("/run/user/1/bus")])
    #expect(DBusAddress.session(env: ["XDG_RUNTIME_DIR": "/run/user/1"], exists: { _ in false }) == nil)
    #expect(DBusAddress.session(env: [:], exists: { _ in true }) == nil)
}
