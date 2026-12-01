import Testing
import Foundation
import PNG
@testable import XlessAssets
@testable import XlessCore

/// A real (decodable) opaque RGB PNG filled with one colour.
func solidPNG(_ size: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
    let px = [PNG.RGBA<UInt8>](repeating: .init(r, g, b, 255), count: size * size)
    let img = PNG.Image(packing: px, size: (size, size), layout: .init(format: .rgb8(palette: [], fill: nil, key: nil)))
    var out = PNGBytes()
    try img.compress(stream: &out, level: 1)
    return Data(out.bytes)
}

func decodePNG(_ d: Data) throws -> PNG.Image {
    var src = PNGBytes(bytes: [UInt8](d))
    return try PNG.Image.decompress(stream: &src)
}

func singleSizeCatalog(icon: Data, filename: String = "i.png") throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cat-\(UUID()).xcassets")
    let set = root.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: root.appendingPathComponent("Contents.json"))
    try Data(#"{"images":[{"filename":"\#(filename)","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#.utf8)
        .write(to: set.appendingPathComponent("Contents.json"))
    try icon.write(to: set.appendingPathComponent(filename))
    return root
}

@Test func normalizeSplitsSingleSizeIconIntoPhoneAndPad() throws {
    // actool files the single-size icon under the phone and pad idioms; AssetKit keeps whatever idiom it is given.
    let src = Data(#"{"images":[{"filename":"a.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"version":1}}"#.utf8)
    let images = try #require((JSONSerialization.jsonObject(with: AssetsStage.normalizedAppIconContents(src)) as? [String: Any])?["images"] as? [[String: Any]])
    #expect(images.map { $0["idiom"] as? String } == ["iphone", "ipad"])
    #expect(images.allSatisfy { $0["filename"] as? String == "a.png" && $0["size"] as? String == "1024x1024" && $0["scale"] as? String == "1x" })
}

@Test func singleSizeDetection() throws {
    #expect(XcodeAppIcon.isSingleSize(Data(#"{"images":[{"filename":"a.png","idiom":"universal","platform":"ios","size":"1024x1024"}]}"#.utf8)))
    #expect(!XcodeAppIcon.isSingleSize(Data(#"{"images":[{"filename":"a.png","idiom":"iphone","scale":"2x","size":"60x60"}]}"#.utf8)))
}

@Test func iconPlistMatchesXcodeForUniversalApp() {
    let p = XcodeAppIcon.plistAdditions(name: "AppIcon", deviceFamily: [1, 2])
    let phone = (p["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
    let pad = (p["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
    #expect(phone?["CFBundleIconFiles"] as? [String] == ["AppIcon60x60"])
    #expect(phone?["CFBundleIconName"] as? String == "AppIcon")
    #expect(pad?["CFBundleIconFiles"] as? [String] == ["AppIcon60x60", "AppIcon76x76"])
    #expect(pad?["CFBundleIconName"] as? String == "AppIcon")
    #expect(p["CFBundleIconName"] == nil)
    #expect(p["CFBundleIconFiles"] == nil)
    #expect(Set(p.keys) == ["CFBundleIcons", "CFBundleIcons~ipad"])
}

@Test func iconPlistNamesIconOnlyForTargetedFamilies() {
    // Observed with Xcode 27.0, TARGETED_DEVICE_FAMILY=1 / =2: both dictionaries and both files are always
    // emitted; CFBundleIconName appears only in the targeted family's dictionary.
    let phoneOnly = XcodeAppIcon.plistAdditions(name: "AppIcon", deviceFamily: [1])
    #expect(((phoneOnly["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] as? String == "AppIcon")
    #expect(((phoneOnly["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] == nil)
    let padOnly = XcodeAppIcon.plistAdditions(name: "AppIcon", deviceFamily: [2])
    #expect(((padOnly["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] == nil)
    #expect(((padOnly["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String]
        == ["AppIcon60x60", "AppIcon76x76"])
}

@Test func looseIconFilesAreDownscaledOpaquePNGs() throws {
    let files = try XcodeAppIcon.looseFiles(name: "AppIcon", icon1024: solidPNG(256, r: 10, g: 200, b: 30))
    #expect(files.map(\.name) == ["AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png"])
    for (f, px) in zip(files, [120, 152]) {
        let img = try decodePNG(f.data)
        #expect(img.size.x == px && img.size.y == px)
        guard case .rgb8 = img.layout.format else { Issue.record("expected opaque RGB, got \(img.layout.format)"); continue }
        let c = img.unpack(as: PNG.RGBA<UInt8>.self)[px * px / 2]
        #expect((c.r, c.g, c.b, c.a) == (10, 200, 30, 255))
    }
}

@Test func downscaleAveragesSourcePixels() throws {
    // 2x2 -> 1x1: left column black, right column white -> mid grey.
    let px: [PNG.RGBA<UInt8>] = [.init(0, 0, 0, 255), .init(255, 255, 255, 255), .init(0, 0, 0, 255), .init(255, 255, 255, 255)]
    let img = PNG.Image(packing: px, size: (2, 2), layout: .init(format: .rgb8(palette: [], fill: nil, key: nil)))
    var out = PNGBytes(); try img.compress(stream: &out)
    let c = try decodePNG(XcodeAppIcon.downscale(png: Data(out.bytes), to: 1)).unpack(as: PNG.RGBA<UInt8>.self)[0]
    #expect((c.r, c.g, c.b) == (128, 128, 128))
}

@Test func iosSingleSizeIconMatchesXcodeBundleLayout() async throws {
    let app = FileManager.default.temporaryDirectory.appendingPathComponent("in-\(UUID())/X.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Plist.write(["CFBundleExecutable": "X", "UIDeviceFamily": [1, 2], "CFBundleIconFile": "old"],
                    to: app.appendingPathComponent("Info.plist"), stage: .assets)
    let cat = try singleSizeCatalog(icon: solidPNG(256, r: 1, g: 2, b: 3))  // small source keeps debug-build PNG coding fast
    let yaml = """
    bundleID: a.b
    teamID: ABCDE12345
    version: "1"
    build: 1
    platforms:
      ios: { minimumOS: "17.0", product: X }
    assets: \(cat.path)
    """
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("out-\(UUID())")
    let r = try await AssetsStage.run(input: app, outputDir: out, platform: .ios,
                                      config: ProjectConfig.parse(yaml: yaml), project: URL(fileURLWithPath: "/"), profile: testProfile())
    let files = try FileManager.default.contentsOfDirectory(atPath: r.path).sorted()
    #expect(files == ["AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png", "Assets.car", "Info.plist"])
    let info = try Plist.read(r.appendingPathComponent("Info.plist"), stage: .assets)
    #expect(info["CFBundleIconName"] == nil)
    #expect(info["CFBundleIconFile"] == nil)
    #expect(info["CFBundleIconFiles"] == nil)
    #expect(((info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String] == ["AppIcon60x60"])
    #expect(((info["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconName"] as? String == "AppIcon")
}

/// A classic multi-size appiconset (one PNG per idiom, size and scale), optionally with the 1024 marketing icon.
func multiSizeCatalog(marketing: Bool) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cat-\(UUID()).xcassets")
    let set = root.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: root.appendingPathComponent("Contents.json"))
    var entries: [(idiom: String, size: String, scale: String, px: Int)] = [
        ("iphone", "20x20", "2x", 40), ("iphone", "60x60", "2x", 120), ("iphone", "60x60", "3x", 180),
        ("ipad", "20x20", "1x", 20), ("ipad", "76x76", "1x", 76), ("ipad", "76x76", "2x", 152), ("ipad", "83.5x83.5", "2x", 167),
    ]
    if marketing { entries.append(("ios-marketing", "1024x1024", "1x", 64)) }  // small stand-in keeps debug-build PNG coding fast
    var images: [[String: Any]] = []
    for e in entries {
        let name = "AppIcon-\(e.idiom)-\(e.size)@\(e.scale).png"
        // The marketing icon gets its own colour so the loose files show which image they were rendered from.
        try (e.idiom == "ios-marketing" ? solidPNG(e.px, r: 7, g: 8, b: 9) : solidPNG(e.px, r: 200, g: 0, b: 0))
            .write(to: set.appendingPathComponent(name))
        images.append(["filename": name, "idiom": e.idiom, "size": e.size, "scale": e.scale])
    }
    try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]])
        .write(to: set.appendingPathComponent("Contents.json"))
    return root
}

private func iosIconRun(catalog cat: URL) async throws -> URL {
    let app = FileManager.default.temporaryDirectory.appendingPathComponent("in-\(UUID())/X.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Plist.write(["CFBundleExecutable": "X", "UIDeviceFamily": [1, 2]], to: app.appendingPathComponent("Info.plist"), stage: .assets)
    let yaml = """
    bundleID: a.b
    teamID: ABCDE12345
    version: "1"
    build: 1
    platforms:
      ios: { minimumOS: "17.0", product: X }
    assets: \(cat.path)
    """
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("out-\(UUID())")
    return try await AssetsStage.run(input: app, outputDir: out, platform: .ios, config: ProjectConfig.parse(yaml: yaml), project: URL(fileURLWithPath: "/"), profile: testProfile())
}

@Test func iosMultiSizeIconCompilesLikeSingleSizeFromMarketingIcon() async throws {
    // App Store Connect rejected AssetKit's per-size output (90023: no 152x152 iPad icon); the marketing icon goes
    // through the validated single-size path instead.
    let multi = try await iosIconRun(catalog: multiSizeCatalog(marketing: true))
    // Same file name: AssetKit stores the source file name in each rendition.
    let single = try await iosIconRun(catalog: singleSizeCatalog(icon: solidPNG(64, r: 7, g: 8, b: 9), filename: "AppIcon-ios-marketing-1024x1024@1x.png"))
    let files = try FileManager.default.contentsOfDirectory(atPath: multi.path).sorted()
    #expect(files == ["AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png", "Assets.car", "Info.plist"])
    #expect(files == (try FileManager.default.contentsOfDirectory(atPath: single.path).sorted()))
    #expect(try Data(contentsOf: multi.appendingPathComponent("Assets.car")) == Data(contentsOf: single.appendingPathComponent("Assets.car")))
    for name in ["AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png"] {
        let d = try Data(contentsOf: multi.appendingPathComponent(name))
        #expect(d == (try Data(contentsOf: single.appendingPathComponent(name))))
        let c = try decodePNG(d).unpack(as: PNG.RGBA<UInt8>.self)[0]
        #expect((c.r, c.g, c.b) == (7, 8, 9))
    }
    let info = try Plist.read(multi.appendingPathComponent("Info.plist"), stage: .assets)
    let ref = try Plist.read(single.appendingPathComponent("Info.plist"), stage: .assets)
    #expect(NSDictionary(dictionary: info).isEqual(to: ref))
    #expect(info["CFBundleIconFiles"] == nil && info["CFBundleIconName"] == nil)
    #expect(((info["CFBundleIcons~ipad"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String]
        == ["AppIcon60x60", "AppIcon76x76"])
}

@Test func iosMultiSizeIconWithout1024IsRefused() async throws {
    do { _ = try await iosIconRun(catalog: multiSizeCatalog(marketing: false)); Issue.record("expected throw") }
    catch let e as XlessError {
        #expect(e.stage == .assets)
        #expect(e.cause.contains("1024"))
        #expect(e.fix == "add a 1024×1024 ios-marketing icon")
    }
}

@Test func normalizedCopyRewritesMultiSizeSetAroundOneImage() throws {
    let cat = try multiSizeCatalog(marketing: true)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("norm-\(UUID())")
    let copy = try AssetsStage.normalizedCatalogCopy(cat, in: dir, singleSizeIcon: "AppIcon-ios-marketing-1024x1024@1x.png")
    let images = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: copy.appendingPathComponent("AppIcon.appiconset/Contents.json")))
        as? [String: Any])?["images"] as? [[String: Any]])
    #expect(images.map { $0["idiom"] as? String } == ["iphone", "ipad"])
    #expect(images.allSatisfy { $0["filename"] as? String == "AppIcon-ios-marketing-1024x1024@1x.png" && $0["size"] as? String == "1024x1024" })
}

// MARK: - MultiSized Image renditions

/// actool writes, next to the `Icon Image` renditions of an app icon, one `MultiSized Image` rendition per idiom: the
/// list of the icon's sizes in points, with the Icon Index of the `Icon Image` that holds each. Without it CoreUI's icon
/// lookup finds no icon in the car (docs/research/parity-known-gaps.md, gap 1; App Store Connect's icon display does not
/// depend on it). The values are those of actool 27.2's car of a single-size icon set.
@Test func iosSingleSizeIconCarListsItsSizePerIdiom() async throws {
    let app = try await iosIconRun(catalog: singleSizeCatalog(icon: solidPNG(64, r: 1, g: 2, b: 3)))
    let car = try CARFile(Data(contentsOf: app.appendingPathComponent("Assets.car")))
    let renditions = try car.tree("RENDITIONS").map { (key: le16s(car.block($0.key)), csi: $0.value) }
    // KEYFORMAT order: appearance, localization, scale, idiom, subtype, dimension2, identifier, element, part.
    #expect(renditions.map { [$0.key[2], $0.key[3], $0.key[5], $0.key[7], $0.key[8]] } == [
        [1, 1, 0, 85, 218], [1, 1, 1, 85, 220],     // phone: the size list, then the icon it points to (Icon Index 1)
        [1, 2, 0, 85, 218], [1, 2, 1, 85, 220],     // pad
    ])
    #expect(Set(renditions.map { $0.key[6] }).count == 1, "one asset name")
    for list in renditions where list.key[8] == 218 {
        #expect(list.csi.count == 236)
        #expect(le16s(list.csi.subdata(in: 36..<38)) == [1010], "CSI layout")
        #expect(list.csi.subdata(in: 40..<47) == Data("AppIcon".utf8))
        // 'MSIS', version 1, one size: 1024 x 1024 points, Icon Index 1.
        #expect(le32s(list.csi.subdata(in: 212..<236)) == [0x4D53_4953, 1, 1, 1024, 1024, 1])
    }
}

#if os(macOS)
private func xcrun(_ args: [String]) throws -> (status: Int32, output: Data) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    p.arguments = args
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, out)
}

/// A full Xcode is selected (the Command Line Tools have assetutil but no actool).
private let hasActool = (try? xcrun(["--find", "actool"]).status == 0) ?? false

/// What `assetutil --info` says of each rendition of `car`, reduced to the fields that say which icon it is.
private func iconRows(_ car: URL) throws -> [String] {
    let info = try xcrun(["assetutil", "--info", car.path])
    let rows = try #require(try JSONSerialization.jsonObject(with: info.output) as? [[String: Any]]).dropFirst()
    return rows.map { r in
        ["AssetType", "Name", "Idiom", "Scale", "Icon Index", "PixelWidth", "PixelHeight", "Opaque"].map { "\($0)=\(r[$0] ?? "-")" }.joined(separator: "|")
            + "|Sizes=\((r["Sizes"] as? [String])?.joined(separator: ",") ?? "-")"
    }.sorted()
}

/// The same single-size icon set through xless's compiler and through this Mac's actool: `assetutil` must list the
/// same renditions, the two `MultiSized Image` ones included (AssetType, Name, Idiom, Scale, Sizes).
@Test(.enabled(if: hasActool)) func iosSingleSizeIconRenditionsMatchActool() async throws {
    let catalog = try singleSizeCatalog(icon: solidPNG(1024, r: 10, g: 120, b: 200))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("actool-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: catalog) }
    let actool = try xcrun(["actool", catalog.path, "--compile", dir.path, "--platform", "iphoneos", "--minimum-deployment-target", "17.0",
                            "--target-device", "iphone", "--target-device", "ipad", "--app-icon", "AppIcon",
                            "--output-partial-info-plist", dir.appendingPathComponent("partial.plist").path,
                            "--output-format", "human-readable-text", "--errors", "--warnings"])
    try #require(actool.status == 0, "actool: \(String(decoding: actool.output, as: UTF8.self))")
    let theirs = try iconRows(dir.appendingPathComponent("Assets.car"))
    #expect(theirs.count == 4)
    #expect(theirs.filter { $0.hasPrefix("AssetType=MultiSized Image|Name=AppIcon|") }.count == 2)

    let ours = try iconRows(try await iosIconRun(catalog: catalog).appendingPathComponent("Assets.car"))
    #expect(ours == theirs)
}
#endif
