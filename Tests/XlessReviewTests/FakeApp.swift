import Foundation

/// An app bundle made up for a test, as files relative to the bundle: written as a `.app` directory or as an `.ipa`.
struct FakeApp {
    var name = "Hello"
    var files: [String: Data] = [:]

    /// An iOS app: Info.plist and its executable.
    static func ios(info: [String: Any] = [:], image: FakeImage = FakeImage()) -> FakeApp {
        var app = FakeApp()
        var plist: [String: Any] = ["CFBundleExecutable": "Hello", "CFBundleIdentifier": "com.example.hello", "CFBundleShortVersionString": "1.2",
                                    "CFBundleVersion": "42", "ITSAppUsesNonExemptEncryption": false]
        plist.merge(info) { $1 }
        app.files["Info.plist"] = plistData(plist)
        app.files["Hello"] = image.data()
        return app
    }

    mutating func framework(_ name: String, image: FakeImage = FakeImage(), privacy: [String: Any]? = nil) {
        files["Frameworks/\(name).framework/Info.plist"] = Self.plistData(["CFBundleExecutable": name])
        files["Frameworks/\(name).framework/\(name)"] = image.data()
        if let privacy { files["Frameworks/\(name).framework/PrivacyInfo.xcprivacy"] = Self.plistData(privacy) }
    }

    static func plistData(_ plist: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// A privacy manifest declaring these required-reason API categories (each with one reason).
    static func privacy(_ categories: [String]) -> [String: Any] {
        ["NSPrivacyAccessedAPITypes": categories.map { ["NSPrivacyAccessedAPIType": $0, "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]] }]
    }

    func writeApp(in dir: URL) throws -> URL {
        let app = dir.appendingPathComponent("\(name).app")
        for (path, data) in files {
            let url = app.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return app
    }

    func writeIPA(in dir: URL) throws -> URL {
        var zip = FakeZip()
        zip.add("Payload/", Data(), deflate: false)
        for path in files.keys.sorted() { zip.add("Payload/\(name).app/\(path)", files[path]!) }
        let url = dir.appendingPathComponent("\(name).ipa")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try zip.data().write(to: url)
        return url
    }
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("xless-review-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
