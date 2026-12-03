import Foundation
import Testing
@testable import XlessReview

@Test func readsStoredAndDeflatedEntries() throws {
    var zip = FakeZip()
    zip.add("Payload/", Data(), deflate: false)
    zip.add("Payload/A.app/Info.plist", Data("plist".utf8), deflate: false)
    zip.add("Payload/A.app/big", Data((0..<200_000).map { UInt8($0 % 251) }))
    // "hello" as zlib's raw deflate writes it (fixed Huffman codes).
    zip.entries.append(.init(name: "hello.txt", data: Data("hello".utf8), raw: Data([0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00])))
    let archive = try ZipArchive(data: zip.data())
    #expect(archive.names == ["Payload/", "Payload/A.app/Info.plist", "Payload/A.app/big", "hello.txt"])
    #expect(try archive.read("Payload/A.app/Info.plist") == Data("plist".utf8))
    #expect(try archive.read("Payload/A.app/big") == Data((0..<200_000).map { UInt8($0 % 251) }))
    #expect(try archive.read("hello.txt") == Data("hello".utf8))
    #expect(try archive.read("Payload/") == nil)
    #expect(try archive.read("missing") == nil)
}

@Test func aLinkIsNotRead() throws {
    var zip = FakeZip()
    zip.entries.append(.init(name: "A.app/link", data: Data("/etc/passwd".utf8), deflate: false, link: true))
    #expect(try ZipArchive(data: zip.data()).read("A.app/link") == nil)
}

@Test func aCorruptEntryIsRefused() throws {
    var zip = FakeZip()
    zip.add("a", Data("some text".utf8), deflate: false)
    var data = zip.data()
    data[data.startIndex + 30 + 1] ^= 0xFF   // a byte of the entry's contents
    let archive = try ZipArchive(data: data)
    #expect(throws: ZipArchive.Problem.self) { try archive.read("a") }
    #expect(throws: ZipArchive.Problem.self) { try archive.read("a", maxSize: 2) }
}

@Test func whatIsNotAZipIsRefused() {
    #expect(throws: ZipArchive.Problem.self) { try ZipArchive(data: Data("not a zip archive at all, only text".utf8)) }
    #expect(throws: ZipArchive.Problem.self) { try ZipArchive(data: Data()) }
    var zip = FakeZip()
    zip.add("a", "text")
    #expect(throws: ZipArchive.Problem.self) { try ZipArchive(data: zip.data().dropLast(30)) }
}
