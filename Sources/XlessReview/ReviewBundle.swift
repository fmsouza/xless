import Foundation
import XlessMachO

/// What `xless release check` reads of a built app (an `.app` directory, or an `.ipa`): the app, its frameworks and its
/// extensions, each with its Info.plist, what its executable links and imports, its signed entitlements and its privacy
/// manifest. Read in Swift alone, so it reads the same on every system.
public struct ReviewBundle {
    public struct Problem: Error, CustomStringConvertible, Equatable {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    public enum Kind: String, Sendable { case app, framework, appex }

    /// The app, a framework or an extension.
    public struct Component {
        public var kind: Kind
        /// How findings name it: `Hello.app/Frameworks/Ads.framework`, `Hello.ipa:Payload/Hello.app`.
        public var path: String
        public var info: [String: Any] = [:]
        public var infoPath: String
        public var executablePath: String?
        public var imports: Set<String> = []
        public var defines: Set<String> = []
        /// LC_LOAD_DYLIB and the like, in load-command order.
        public var linked: [String] = []
        /// The Objective-C class names the executable holds (`__objc_classname`), which stripping leaves.
        public var classNames: Set<String> = []
        public var archs: [String] = []
        public var buildVersion: BuildVersion?
        /// Whether the executable has a code signature; `entitlements` are what it carries (nil when it is not signed).
        public var signed = false
        public var entitlements: [String: Any]?
        public var privacyManifest: [String: Any]?
        public var privacyManifestPath: String?
        /// The URLs of the executable's C strings (the app's only).
        var stringURLs: [String] = []

        /// The name of every library it links (`Contacts`, `Ads`), from the path's last component.
        public var linkedNames: Set<String> { Set(linked.map { ($0 as NSString).lastPathComponent }) }
    }

    /// How findings name the build.
    public var path: String
    /// The app first, then its frameworks, then its extensions.
    public var components: [Component]
    public var app: Component { components[0] }
    /// The privacy manifests of resource bundles inside the app (`Kit_Privacy.bundle/PrivacyInfo.xcprivacy`), where
    /// statically linked libraries keep theirs.
    public var resourceManifests: [(path: String, plist: [String: Any])]
    /// The http and https URLs in the app's Info.plist, its executable's C strings and its JavaScript bundle.
    public var urls: [(path: String, url: String)]
    /// IOS, MAC_OS, TV_OS, VISION_OS or WATCH_OS.
    public var platform: String
    /// Built for a simulator.
    public var simulator: Bool
    /// The embedded provisioning profile lists devices (development or ad hoc), or allows every device (enterprise).
    public var developmentProfile: Bool

    /// Info.plist, privacy manifests and provisioning profiles larger than this are not read.
    static let smallFileLimit = 16 << 20

    public static func read(_ url: URL) throws -> ReviewBundle {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw Problem("\(url.path) does not exist") }
        let files: any BundleFiles
        let root: String
        switch ext {
        case "app" where isDirectory.boolValue:
            files = DirectoryFiles(root: url)
            root = name
        case "ipa" where !isDirectory.boolValue:
            let zip: ZipArchive
            do { zip = try ZipArchive(contentsOf: url) } catch { throw Problem("\(url.path) cannot be read: \(error)") }
            guard let app = zip.names.lazy.compactMap({ $0.wholeMatch(of: /Payload\/([^\/]+\.app)\/.*/).map { String($0.1) } }).first else {
                throw Problem("\(url.path) has no Payload/<App>.app: it is not an app's .ipa")
            }
            files = ZipFiles(zip: zip, prefix: "Payload/\(app)/")
            root = "\(name):Payload/\(app)"
        case "pkg":
            throw Problem("\(url.path) is an installer package, which xless does not read: check the .app it holds (.xless/build/macos/signed/)")
        default:
            throw Problem("\(url.path) is neither an .app nor an .ipa")
        }
        return try Reader(files: files, root: root).read(path: root)
    }
}

// MARK: - Reading

/// The files of a bundle, by their path relative to it.
protocol BundleFiles {
    func exists(_ path: String) -> Bool
    /// The names directly inside `dir` ("" is the bundle).
    func children(of dir: String) -> [String]
    /// nil: no such file.
    func read(_ path: String, maxSize: Int) throws -> Data?
}

struct DirectoryFiles: BundleFiles {
    let root: URL

    func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
    func children(of dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url(dir).path)) ?? []).sorted() }

    func read(_ path: String, maxSize: Int) throws -> Data? {
        let u = url(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
        guard size <= maxSize else { throw ReviewBundle.Problem("\(path) is larger than \(maxSize) bytes") }
        return try Data(contentsOf: u, options: .alwaysMapped)
    }
}

struct ZipFiles: BundleFiles {
    let zip: ZipArchive
    let prefix: String
    let names: Set<String>

    init(zip: ZipArchive, prefix: String) {
        self.zip = zip
        self.prefix = prefix
        names = Set(zip.names.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    func exists(_ path: String) -> Bool { names.contains(path) || names.contains(path + "/") || !children(of: path).isEmpty }

    func children(of dir: String) -> [String] {
        let start = dir.isEmpty ? "" : dir + "/"
        var out: Set<String> = []
        for n in names where n.hasPrefix(start) && n.count > start.count {
            if let first = n.dropFirst(start.count).split(separator: "/").first { out.insert(String(first)) }
        }
        return out.sorted()
    }

    func read(_ path: String, maxSize: Int) throws -> Data? {
        do { return try zip.read(prefix + path, maxSize: maxSize) } catch { throw ReviewBundle.Problem("\(error)") }
    }
}

private struct Reader {
    let files: any BundleFiles
    let root: String

    func display(_ rel: String) -> String { rel.isEmpty ? root : "\(root)/\(rel)" }
    func join(_ a: String, _ b: String) -> String { a.isEmpty ? b : "\(a)/\(b)" }

    func plist(_ rel: String) throws -> [String: Any]? {
        guard let data = try files.read(rel, maxSize: ReviewBundle.smallFileLimit) else { return nil }
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ReviewBundle.Problem("\(display(rel)) is not a property list")
        }
        return dict
    }

    /// Where a bundle at `dir` keeps its Info.plist, executable and resources: flat (iOS) or in Contents/ (macOS);
    /// a macOS framework keeps its Info.plist in Resources/.
    func layout(_ dir: String, kind: ReviewBundle.Kind) -> (info: String, executableDir: String, resources: String, contents: String) {
        if files.exists(join(dir, "Contents/Info.plist")) {
            let c = join(dir, "Contents")
            return (join(c, "Info.plist"), join(c, "MacOS"), join(c, "Resources"), c)
        }
        if kind == .framework, !files.exists(join(dir, "Info.plist")), files.exists(join(dir, "Resources/Info.plist")) {
            return (join(dir, "Resources/Info.plist"), dir, join(dir, "Resources"), dir)
        }
        return (join(dir, "Info.plist"), dir, dir, dir)
    }

    func component(_ dir: String, kind: ReviewBundle.Kind) throws -> ReviewBundle.Component {
        let l = layout(dir, kind: kind)
        var c = ReviewBundle.Component(kind: kind, path: display(dir), infoPath: display(l.info))
        guard let info = try plist(l.info) else {
            if kind == .app { throw ReviewBundle.Problem("\(display(l.info)) is missing: it is not an app bundle") }
            return c
        }
        c.info = info
        let bundleName = (dir as NSString).lastPathComponent
        let executable = info["CFBundleExecutable"] as? String ?? (bundleName as NSString).deletingPathExtension
        let exe = join(l.executableDir, executable)
        if let data = try files.read(exe, maxSize: Int.max) {
            c.executablePath = display(exe)
            do {
                guard MachO.isMachO(data) else { throw MachOError.notMachO }
                (c.imports, c.defines) = try MachO.symbols(in: data)
                c.linked = try MachO.linkedLibraries(in: data)
                c.classNames = Set(try MachO.cStrings(in: data, sections: ["__objc_classname"]))
                c.archs = try MachO.sliceArchitectures(in: data).map(\.name)
                c.buildVersion = try MachO.buildVersions(in: data).first
                if kind == .app { c.stringURLs = try MachO.cStrings(in: data, sections: ["__cstring"]).filter { $0.contains("://") }.flatMap(ReviewText.urls) }
                c.signed = try MachO.loadCommandTypes(in: data).contains(0x1d)
                if c.signed {
                    c.entitlements = [:]
                    if let xml = try MachO.signedEntitlements(in: data) {
                        guard let e = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else {
                            throw ReviewBundle.Problem("the entitlements signed into \(display(exe)) are not a property list")
                        }
                        c.entitlements = e
                    }
                }
            } catch let e as ReviewBundle.Problem { throw e } catch {
                throw ReviewBundle.Problem("\(display(exe)) is not a Mach-O executable xless can read (\(error))")
            }
        } else if kind == .app {
            throw ReviewBundle.Problem("\(display(exe)), the app's executable (CFBundleExecutable), is missing")
        }
        let manifest = join(l.resources, "PrivacyInfo.xcprivacy")
        if let p = try plist(manifest) { c.privacyManifest = p; c.privacyManifestPath = display(manifest) }
        return c
    }

    func read(path: String) throws -> ReviewBundle {
        let app = try component("", kind: .app)
        let l = layout("", kind: .app)
        var components = [app]
        let frameworks = join(l.contents, "Frameworks")
        for name in files.children(of: frameworks) where name.hasSuffix(".framework") {
            components.append(try component(join(frameworks, name), kind: .framework))
        }
        let plugins = join(l.contents, "PlugIns")
        for name in files.children(of: plugins) where name.hasSuffix(".appex") {
            components.append(try component(join(plugins, name), kind: .appex))
        }
        var resourceManifests: [(String, [String: Any])] = []
        for name in files.children(of: l.resources) where name.hasSuffix(".bundle") {
            let rel = join(join(l.resources, name), "PrivacyInfo.xcprivacy")
            if let p = try plist(rel) { resourceManifests.append((display(rel), p)) }
        }

        var urls: [(String, String)] = []
        for text in Self.strings(in: app.info) { for u in ReviewText.urls(in: text) { urls.append((app.infoPath, u)) } }
        if let exe = app.executablePath { urls += app.stringURLs.map { (exe, $0) } }
        let script = join(l.resources, "main.jsbundle")
        if let data = try files.read(script, maxSize: Int.max) {
            for u in ReviewText.urls(in: String(decoding: data, as: UTF8.self)) { urls.append((display(script), u)) }
        }

        var developmentProfile = false
        for profile in [join(l.contents, "embedded.mobileprovision"), join(l.contents, "embedded.provisionprofile")] {
            if let data = try files.read(profile, maxSize: ReviewBundle.smallFileLimit) {
                developmentProfile = data.range(of: Data("<key>ProvisionedDevices</key>".utf8)) != nil
                    || data.range(of: Data("<key>ProvisionsAllDevices</key>".utf8)) != nil
            }
        }

        let (platform, simulator) = Self.platform(app.buildVersion?.platform, macLayout: l.contents != "")
        return ReviewBundle(path: path, components: components, resourceManifests: resourceManifests, urls: urls, platform: platform,
                            simulator: simulator, developmentProfile: developmentProfile)
    }

    /// LC_BUILD_VERSION's platform → App Store Connect's, and whether it is a simulator's.
    static func platform(_ value: UInt32?, macLayout: Bool) -> (String, Bool) {
        switch value {
        case 1?, 6?: ("MAC_OS", false)
        case 2?: ("IOS", false)
        case 3?: ("TV_OS", false)
        case 4?: ("WATCH_OS", false)
        case 7?: ("IOS", true)
        case 8?: ("TV_OS", true)
        case 9?: ("WATCH_OS", true)
        case 11?: ("VISION_OS", false)
        case 12?: ("VISION_OS", true)
        default: (macLayout ? "MAC_OS" : "IOS", false)
        }
    }

    /// Every string in a property list, at any depth.
    static func strings(in value: Any) -> [String] {
        switch value {
        case let s as String: [s]
        case let a as [Any]: a.flatMap(strings)
        case let d as [String: Any]: d.keys.sorted().flatMap { strings(in: d[$0]!) }
        default: []
        }
    }
}
