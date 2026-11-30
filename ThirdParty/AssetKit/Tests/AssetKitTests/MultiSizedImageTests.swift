import Foundation
import Testing
@testable import AssetKit

/// The `MultiSized Image` rendition actool writes for an app icon, one per idiom, next to its `Icon Image`
/// renditions: the list of the icon's sizes (in points) and the Icon Index (the Dimension2 key attribute) of the
/// `Icon Image` renditions that hold each. Every expected value here was read from actool 27.2 (Xcode 27B52) cars:
/// a single-size set (one universal 1024x1024 image), a per-size set (phone 20, 29 and 60 points; pad 20, 76 and
/// 83.5; the 1024 marketing icon) and this package's `Test.xcassets` icon (phone 60 points at 2x and 3x).
@Suite("MultiSized Image")
struct MultiSizedImageTests {
    static func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8 }
    static func u32(_ d: Data, _ o: Int) -> UInt32 { UInt32(u16(d, o)) | UInt32(u16(d, o + 2)) << 16 }
    static func words(_ d: Data) -> [UInt32] { stride(from: 0, to: d.count - 3, by: 4).map { u32(d, $0) } }

    static func rendition(_ idiom: Idiom, sizes: [MultiSizedBody.Size] = [.init(width: 1024, height: 1024, index: 1)]) -> Rendition {
        Rendition(name: "AppIcon", idiom: idiom, scale: .x1, appearance: nil, gamut: nil, body: .multiSized(MultiSizedBody(sizes: sizes)))
    }

    @Test("CSI record of a single-size icon: 184-byte header, TVL 1004 and 1006, a 24-byte MSIS body")
    func csiSingleSize() {
        let csi = CSIWriter.multiSized(name: "AppIcon", body: MultiSizedBody(sizes: [.init(width: 1024, height: 1024, index: 1)]))
        #expect(csi.count == 236)                                   // assetutil: SizeOnDisk 236
        #expect(csi.prefix(4) == Data("ISTC".utf8))
        #expect(Self.u32(csi, 4) == 1, "version")
        #expect((8..<36).allSatisfy { csi[$0] == 0 }, "flags, width, height, scale, pixel format, colour space and modtime are 0")
        #expect(Self.u16(csi, 36) == 1010, "layout")
        #expect(Self.u16(csi, 38) == 0)
        #expect(csi.subdata(in: 40..<168) == Data("AppIcon".utf8) + Data(count: 121), "the asset's name, not a file name")
        #expect(Self.u32(csi, 168) == 28, "TVL length")
        #expect(Self.u32(csi, 172) == 1, "bitmap count")
        #expect(Self.u32(csi, 176) == 0)
        #expect(Self.u32(csi, 180) == 24, "body length")
        // TVL: 1004 = (0, 0.0) and 1006 = 1, as a named colour has them.
        #expect(Self.words(csi.subdata(in: 184..<212)) == [1004, 8, 0, 0, 1006, 4, 1])
        // Body: 'MSIS' (file bytes S,I,S,M), version 1, the number of sizes, then width, height and index of each.
        #expect(csi.subdata(in: 212..<216) == Data("SISM".utf8))
        #expect(Self.words(csi.subdata(in: 212..<236)) == [0x4D53_4953, 1, 1, 1024, 1024, 1])
    }

    @Test("Body of a per-size icon's phone rendition: three sizes, 12 bytes each")
    func csiSeveralSizes() {
        let csi = CSIWriter.multiSized(name: "AppIcon", body: MultiSizedBody(sizes: [
            .init(width: 20, height: 20, index: 1), .init(width: 29, height: 29, index: 2), .init(width: 60, height: 60, index: 3),
        ]))
        #expect(csi.count == 260)
        #expect(Self.u32(csi, 180) == 48)
        #expect(Self.words(csi.subdata(in: 212..<260)) == [0x4D53_4953, 1, 3, 20, 20, 1, 29, 29, 2, 60, 60, 3])
    }

    @Test("Key: element 85, part 218, scale 1, the idiom, no Dimension2")
    func key() {
        for (idiom, token) in [(Idiom.iphone, UInt16(1)), (.ipad, 2)] {
            let key = RenditionKey(rendition: Self.rendition(idiom))
            #expect(key == RenditionKey(scale: 1, idiom: token, dimension2: 0, identifier: UInt16(FacetKeys.nameHash("AppIcon") & 0xFFFF), element: 85, part: 218))
        }
    }

    @Test("BITMAPKEYS of a single-size icon: Dimension2 takes 0 (the size list) and 1 (the icon)")
    func bitmapKeys() {
        func icon(_ idiom: Idiom) -> Rendition {
            Rendition(name: "AppIcon", idiom: idiom, scale: .x1, appearance: nil, gamut: nil,
                      body: .bitmap(BitmapBody(width: 1, height: 1, pixelsBGRA: [0, 0, 0, 255], colorSpaceID: 1, kind: .appIcon, isOpaque: true, renditionName: "x.png")))
        }
        let d = BitmapKeys.descriptor(renditions: [icon(.iphone), icon(.ipad), Self.rendition(.iphone), Self.rendition(.ipad)])
        let none = UInt32.max
        #expect(Self.words(d) == [1, 0, 40, 9, none, 1, 2, 6, 1, 3, none, none, none])
    }

    /// A catalog whose only asset is `AppIcon`, made of `images` (idiom, size in points, scale), each a copy of the
    /// test fixture's PNG: AssetKit takes an icon's size from Contents.json, not from its pixels.
    static func catalog(_ images: [(idiom: String, size: String, scale: String)]) throws -> URL {
        let png = try #require(Bundle.module.url(forResource: "Test", withExtension: "xcassets", subdirectory: "Fixtures"))
            .appendingPathComponent("AppIcon.appiconset/icon@2x.png")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("multisized-\(UUID().uuidString).xcassets", isDirectory: true)
        let set = root.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: root.appendingPathComponent("Contents.json"))
        try FileManager.default.copyItem(at: png, to: set.appendingPathComponent("icon.png"))
        let entries = images.map { ["filename": "icon.png", "idiom": $0.idiom, "size": $0.size, "scale": $0.scale] }
        try JSONSerialization.data(withJSONObject: ["images": entries, "info": ["author": "xcode", "version": 1]])
            .write(to: set.appendingPathComponent("Contents.json"))
        return root
    }

    /// The single-size form: the 1024 icon filed under the phone and pad idioms at 1x.
    static let singleSize = [(idiom: "iphone", size: "1024x1024", scale: "1x"), (idiom: "ipad", size: "1024x1024", scale: "1x")]

    /// The RENDITIONS tree of a car: each key's tokens (KEYFORMAT order) and its CSI record, in tree order.
    static func renditions(_ car: Data) throws -> [(key: [UInt16], csi: Data)] {
        let d = Data(car)
        func be32(_ o: Int) -> Int { Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3]) }
        let index = be32(0x10)
        func block(_ id: Int) -> Data { let a = be32(index + 4 + 8 * id); return d.subdata(in: a..<(a + be32(index + 8 + 8 * id))) }
        var p = be32(0x18) + 4
        var tree: Int?
        for _ in 0..<be32(be32(0x18)) {
            let n = Int(d[p + 4])
            if String(decoding: d[(p + 5)..<(p + 5 + n)], as: UTF8.self) == "RENDITIONS" { tree = be32(p) }
            p += 5 + n
        }
        let header = block(try #require(tree))
        let leaf = be32(index + 4 + 8 * (Int(header[8]) << 24 | Int(header[9]) << 16 | Int(header[10]) << 8 | Int(header[11])))
        return (0..<(Int(d[leaf + 2]) << 8 | Int(d[leaf + 3]))).map { i in
            let key = block(be32(leaf + 16 + 8 * i))
            return (stride(from: 0, to: key.count, by: 2).map { u16(key, $0) }, block(be32(leaf + 12 + 8 * i)))
        }
    }

    static func compile(_ images: [(idiom: String, size: String, scale: String)]) async throws -> Data {
        let catalog = try catalog(images)
        defer { try? FileManager.default.removeItem(at: catalog) }
        return try await XCAssetCompiler(deploymentTarget: "17.0", svgRasterizer: StubSVGRasterizer()).compile(catalog: catalog).carData
    }

    @Test("A single-size icon compiles to actool's four renditions, in its order: per idiom the size list, then the icon")
    func singleSizeCar() async throws {
        let car = try await Self.compile(Self.singleSize)
        let id = UInt16(FacetKeys.nameHash("AppIcon") & 0xFFFF)
        let renditions = try Self.renditions(car)
        // appearance, localization, scale, idiom, subtype, dimension2, identifier, element, part
        #expect(renditions.map(\.key) == [
            [0, 0, 1, 1, 0, 0, id, 85, 218], [0, 0, 1, 1, 0, 1, id, 85, 220],
            [0, 0, 1, 2, 0, 0, id, 85, 218], [0, 0, 1, 2, 0, 1, id, 85, 220],
        ])
        let sizeList = CSIWriter.multiSized(name: "AppIcon", body: MultiSizedBody(sizes: [.init(width: 1024, height: 1024, index: 1)]))
        #expect(renditions[0].csi == sizeList)
        #expect(renditions[2].csi == sizeList)
        // CARHEADER counts every rendition, the size lists included.
        let header = try #require(car.range(of: Data("RATC".utf8))).lowerBound
        #expect(Self.u32(car, header + 16) == 4)
    }

    @Test("One size at several scales (this package's fixture icon): one size list for the idiom, index 1")
    func oneSizeAtTwoScales() async throws {
        let car = try await Self.compile([(idiom: "iphone", size: "60x60", scale: "2x"), (idiom: "iphone", size: "60x60", scale: "3x")])
        let lists = try Self.renditions(car).filter { $0.key[8] == 218 }
        #expect(lists.map(\.key).map { [$0[2], $0[3], $0[5]] } == [[1, 1, 0]])
        #expect(lists.first.map { Self.words($0.csi.subdata(in: 212..<$0.csi.count)) } == [0x4D53_4953, 1, 1, 60, 60, 1])
    }

    @Test("An icon set of several sizes gets no size list: AssetKit files every icon under Icon Index 1, actool one index per size")
    func severalSizesAreLeftAlone() async throws {
        let car = try await Self.compile([(idiom: "iphone", size: "20x20", scale: "2x"), (idiom: "iphone", size: "60x60", scale: "2x"),
                                          (idiom: "ipad", size: "76x76", scale: "2x")])
        #expect(try Self.renditions(car).allSatisfy { $0.key[8] == 220 })
    }

    @Test("So does an icon for another idiom: only the phone and pad lists were read from actool")
    func otherIdiomsAreLeftAlone() async throws {
        let car = try await Self.compile([(idiom: "iphone", size: "1024x1024", scale: "1x"), (idiom: "ios-marketing", size: "1024x1024", scale: "1x")])
        #expect(try Self.renditions(car).allSatisfy { $0.key[8] == 220 })
    }

    @Test("assetutil lists the size lists of a single-size icon as actool's", .enabled(if: ProcessLauncher.isAvailable))
    func assetutilRows() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("xcasset-multisized-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let car = scratch.appendingPathComponent("Assets.car"), thin = scratch.appendingPathComponent("thin.car")
        try await Self.compile(Self.singleSize).write(to: car)
        let run = try ProcessLauncher.run(executable: "/usr/bin/xcrun", arguments: ["assetutil", "--info", car.path])
        #expect(run.exitCode == 0, "\(String(decoding: run.stderr, as: UTF8.self))")
        let rows = try #require(try JSONSerialization.jsonObject(with: run.stdout) as? [[String: Any]]).dropFirst()
        func line(_ r: [String: Any]) -> String {
            let sizes = (r["Sizes"] as? [String])?.joined(separator: ",") ?? "-"
            return "\(r["AssetType"] ?? "-")|\(r["Name"] ?? "-")|\(r["Idiom"] ?? "-")|\(r["Scale"] ?? "-")|\(r["Icon Index"] ?? "-")|\(sizes)"
        }
        // What `assetutil --info` says of actool 27.2's car of a single-size icon (AssetType, Name, Idiom, Scale, Icon Index, Sizes).
        #expect(rows.map(line).sorted() == [
            "Icon Image|AppIcon|pad|1|1|-",
            "Icon Image|AppIcon|phone|1|1|-",
            "MultiSized Image|AppIcon|pad|1|-|1024x1024 index:1 idiom:pad",
            "MultiSized Image|AppIcon|phone|1|-|1024x1024 index:1 idiom:phone",
        ])
        for r in rows where r["AssetType"] as? String == "MultiSized Image" { #expect(r["SizeOnDisk"] as? Int == 236) }

        let validate = try ProcessLauncher.run(executable: "/usr/bin/xcrun", arguments: ["assetutil", "--validate-file", car.path])
        #expect(validate.exitCode == 0, "\(String(decoding: validate.stdout + validate.stderr, as: UTF8.self))")
        // Thinning, as App Store processing does per device (ITMS-90562 when the car cannot be opened for it); the thinned
        // car keeps the device's icon and its size list.
        let thinning = try ProcessLauncher.run(executable: "/usr/bin/xcrun", arguments: [
            "assetutil", "-i", "phone", "-s", "3", "-p", "srgb", "-M", "4", "-g", "MTL5,1", "-r", "2026", "-o", thin.path, car.path,
        ])
        #expect(FileManager.default.fileExists(atPath: thin.path), "\(String(decoding: thinning.stdout + thinning.stderr, as: UTF8.self))")
        let thinInfo = try ProcessLauncher.run(executable: "/usr/bin/xcrun", arguments: ["assetutil", "--info", thin.path])
        let thinRows = try #require(try JSONSerialization.jsonObject(with: thinInfo.stdout) as? [[String: Any]]).dropFirst()
        #expect(thinRows.map(line).sorted() == ["Icon Image|AppIcon|phone|1|1|-", "MultiSized Image|AppIcon|phone|1|-|1024x1024 index:1 idiom:phone"])
    }
}
