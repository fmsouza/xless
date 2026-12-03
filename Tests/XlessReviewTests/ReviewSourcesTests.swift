import Foundation
import Testing
import XlessCore
import XlessStore
@testable import XlessReview

private func project() throws -> URL {
    let root = try tempDir()
    let store = root.appendingPathComponent("appstore/en-US")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    try Data("bundleID: com.example.hello\nplatform: IOS\nreviewCheck:\n  ignore:\n  - rule: encryption-key\n    reason: answered per build\n".utf8)
        .write(to: root.appendingPathComponent("appstore/app.yml"))
    try Data("Also on Android\n".utf8).write(to: store.appendingPathComponent("description.txt"))
    return root
}

@Test func theDefaultBuildIsTheSignedAppElseTheIPA() throws {
    let root = try project()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = StagePaths(project: root, platform: .ios)
    #expect(ReviewSources.defaultBuild(project: root, platform: "IOS").url == nil)
    #expect(ReviewSources.defaultBuild(project: root, platform: "IOS").note.contains(".xless/build/ios/signed"))
    let ipa = try FakeApp.ios().writeIPA(in: paths.out)
    #expect(ReviewSources.defaultBuild(project: root, platform: "IOS").url == ipa)
    let app = try FakeApp.ios().writeApp(in: paths.signed)
    #expect(ReviewSources.defaultBuild(project: root, platform: "IOS").url?.standardizedFileURL.path == app.standardizedFileURL.path)
    #expect(ReviewSources.defaultBuild(project: root, platform: "TV_OS").url == nil)
}

@Test func theInputHasTheBuildTheListingAndTheIgnores() throws {
    let root = try project()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try FakeApp.ios().writeIPA(in: StagePaths(project: root, platform: .ios).out)
    var sources = ReviewSources(project: root, platform: "IOS", manifestDir: root.appendingPathComponent("appstore"))
    sources.ignore = ["debug-host": "on the command line"]
    let input = try sources.input()
    #expect(input.bundle?.path == "Hello.ipa:Payload/Hello.app")
    #expect(input.manifest?.app.bundleID == "com.example.hello")
    #expect(input.ignore == ["encryption-key": "answered per build", "debug-host": "on the command line"])
    let report = ReviewCheck.run(input)
    #expect(report.findings.map(\.rule).contains("other-platforms"))
}

@Test func aBuildGivenThatCannotBeReadIsAnError() throws {
    let root = try project()
    defer { try? FileManager.default.removeItem(at: root) }
    var sources = ReviewSources(project: root, platform: "IOS", manifestDir: nil)
    sources.build = root.appendingPathComponent("missing.ipa")
    #expect(throws: XlessError.self) { try sources.input() }
}

@Test func theSubmissionChecksTheLocalBuildOnlyWhenItIsTheOneSubmitted() throws {
    let root = try project()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try FakeApp.ios().writeApp(in: StagePaths(project: root, platform: .ios).signed)
    let sources = ReviewSources(project: root, platform: "IOS", manifestDir: root.appendingPathComponent("appstore"))
    let same = sources.preflight(submitted: (version: "1.2", number: "42"))
    #expect(same.contains { $0.status == .failed && $0.message.hasPrefix("other-platforms") })
    #expect(!same.contains { $0.status == .skipped })
    let other = sources.preflight(submitted: (version: "1.2", number: "43"))
    #expect(other.contains { $0.status == .skipped && $0.message.contains("1.2+42") && $0.message.contains("1.2+43") })
    #expect(other.contains { $0.status == .failed && $0.message.hasPrefix("other-platforms") }, "the listing is still checked")
    var clean = ReviewSources(project: root, platform: "IOS", manifestDir: nil)
    clean.ignore = [:]
    #expect(clean.preflight(submitted: (version: "1.2", number: "42")).contains { $0.status == .ok })
}
