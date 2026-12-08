import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import XlessSign
@testable import XlessASC
@testable import XlessCore

/// A project + finalized bundle + mock App Store Connect that returns a matching certificate, the bundle ID
/// and an active profile with `profileEntitlements`.
struct SignFixture {
    let project: URL, input: URL, outputDir: URL, key: SigningKey, transport: MockTransport, config: ProjectConfig

    /// `absoluteEntitlements`: the entitlements file lives outside the project and xless.yml names it by absolute path (as a
    /// Tauri overlay's `macos.entitlements` does once `OverlayLocation.load` resolved it).
    init(profileEntitlements: [String: Any], userEntitlements: [String: Any] = [:], teamID: String = "ABCDE12345", tail: [(Int, String)]? = nil,
         absoluteEntitlements: Bool = false) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sign-\(UUID())", isDirectory: true)
        project = root.appendingPathComponent("proj", isDirectory: true)
        input = root.appendingPathComponent("final/X.app", isDirectory: true)
        outputDir = root.appendingPathComponent("signed", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        try Plist.write(["CFBundleExecutable": "X", "CFBundleIdentifier": "a.b"], to: input.appendingPathComponent("Info.plist"), stage: .sign)
        try Data("not a Mach-O".utf8).write(to: input.appendingPathComponent("X"))
        let entitlements = absoluteEntitlements ? root.appendingPathComponent("elsewhere/ios.entitlements") : project.appendingPathComponent("ios.entitlements")
        try FileManager.default.createDirectory(at: entitlements.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Plist.write(userEntitlements, to: entitlements, format: .xml, stage: .sign)
        config = try ProjectConfig.parse(yaml: """
        bundleID: a.b
        teamID: \(teamID)
        version: "1.0"
        build: 1
        platforms:
          ios: { minimumOS: "17.0", product: X, entitlements: "\(absoluteEntitlements ? entitlements.path : "ios.entitlements")" }
        """)
        key = try SigningKey.generate()
        let profile = try fakeProfile(profileEntitlements).base64EncodedString()
        let head: [(Int, String)] = [
            (200, #"{"data":[\#(certJSON(id: "C1", der: try selfSigned(key)))]}"#),
            (200, #"{"data":[{"type":"bundleIds","id":"B1","attributes":{"identifier":"a.b","platform":"UNIVERSAL"}}]}"#),
        ]
        transport = MockTransport(head + (tail ?? usedProfile(profile)))
    }

    func run(portal: (any PortalCapabilityEnabling)? = nil, updatesOff: String? = nil, said: SaidLines? = nil) async throws -> URL {
        try await SignStage.run(input: input, outputDir: outputDir, platform: .ios, config: config, project: project,
                                secrets: Secrets(env: ["XLESS_DIST_KEY": key.pem]),
                                client: ASCClient(credentials: testCreds, transport: transport, sleep: { _ in }),
                                updatesOff: updatesOff, portal: portal, say: { said?.lines.append($0) })
    }

    var leftApps: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: outputDir.path)) ?? []).filter { $0.hasSuffix(".app") }
    }
}

/// Portal-only capabilities: the App Store Connect API has no capability type for them (ruling R13).
let ageRange = "com.apple.developer.declared-age-range"

func teamProfile() -> [String: Any] { ["application-identifier": "ABCDE12345.a.b", "com.apple.developer.team-identifier": "ABCDE12345",
                                  "beta-reports-active": true, "get-task-allow": false] }

/// ASC replies to reading the profile signing uses: the listing, the profile, its certificates.
func usedProfile(_ content: String, id: String = "P1") -> [(Int, String)] {
    let attributes = #""name":"xless a.b IOS_APP_STORE","profileState":"ACTIVE","profileType":"IOS_APP_STORE","expirationDate":"\#(future)""#
    return [
        (200, #"{"data":[{"type":"profiles","id":"\#(id)","attributes":{\#(attributes)}}]}"#),
        (200, #"{"data":{"type":"profiles","id":"\#(id)","attributes":{\#(attributes),"profileContent":"\#(content)"},"relationships":{"bundleId":{"data":{"type":"bundleIds","id":"B1"}}}}}"#),
        (200, #"{"data":[{"type":"certificates","id":"C1"}]}"#),
    ]
}

/// ASC replies to replacing that profile: delete it, create `fresh`.
func refreshSteps(fresh: [String: Any]) throws -> [(Int, String)] {
    [(204, ""), (201, #"{"data":{"type":"profiles","id":"P2","attributes":{"profileContent":"\#(try fakeProfile(fresh).base64EncodedString())"}}}"#)]
}

@Test func entitlementGateFailureLeavesNoSignedBundle() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [ageRange: true], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())))
    try FileManager.default.createDirectory(at: f.outputDir.appendingPathComponent("X.app"), withIntermediateDirectories: true)   // stale
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.stage == .sign); #expect(e.cause.contains(ageRange)) }
    #expect(f.leftApps.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: f.outputDir.path + ".partial"))
}

@Test func signFailureAfterCopyLeavesNoSignedBundle() async throws {
    // Everything checks out, then rcodesign fails (absent, or rejects the fake executable) after the bundle was copied.
    let f = try SignFixture(profileEntitlements: teamProfile())
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.stage == .sign); #expect(e.cause.contains("rcodesign")) }
    #expect(f.leftApps.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: f.outputDir.path + ".partial"))
}

@Test func teamIDMismatchFailsAtSign() async throws {
    var profile = teamProfile()
    profile["com.apple.developer.team-identifier"] = "ZYXWV98765"
    profile["application-identifier"] = "ZYXWV98765.a.b"
    let f = try SignFixture(profileEntitlements: profile)
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError {
        #expect(e.description == "[sign] xless.yml teamID ABCDE12345 ≠ team ZYXWV98765 of the App Store Connect key — set teamID: ZYXWV98765 in xless.yml")
    }
    #expect(f.leftApps.isEmpty)
}

@Test func unmappedGatedKeyGrantedByProfileProceeds() async throws {
    var granted = teamProfile(); granted[appAttest] = "production"
    let f = try SignFixture(profileEntitlements: granted, userEntitlements: [appAttest: "production"])
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.cause.contains("rcodesign")) }   // past every entitlement check; only the fake Mach-O fails
    #expect(f.transport.requests.allSatisfy { $0.httpMethod == "GET" })
}

@Test func unmappedGatedKeyNotGrantedRefreshesProfileThenRefuses() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [appAttest: "production"], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())))
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError {
        #expect(e.cause == "entitlement '\(appAttest)' is not granted by the provisioning profile for a.b; its capability (App Attest) is portal-only: the App Store Connect API cannot enable it")
        #expect(e.fix == "enable it with `xless bundle-ids capabilities a.b enable APP_ATTEST` (Apple ID web session) or at developer.apple.com/account/resources/identifiers, then re-run; after `xless auth login --keep`, `sign` enables it by itself. \(Entitlements.finishFirst)")
    }
    #expect(f.transport.requests.map { $0.httpMethod ?? "" }.suffix(3) == ["GET", "DELETE", "POST"])
    #expect(f.leftApps.isEmpty)
}

@Test func unmappedGatedKeyEnabledByHandIsPickedUpByRefresh() async throws {
    var granted = teamProfile(); granted[appAttest] = "production"
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [appAttest: "production"], tail: usedProfile(old) + (try refreshSteps(fresh: granted)))
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.cause.contains("rcodesign")) }
}

@Test func memoryLimitKeyIsPortalOnlyAndGoesToProfileCheck() async throws {
    let key = "com.apple.developer.kernel.increased-memory-limit"
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [key: true], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())))
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError {
        #expect(e.cause.contains("'\(key)' is not granted by the provisioning profile"))
        #expect(e.fix.contains("`xless bundle-ids capabilities a.b enable INCREASED_MEMORY_LIMIT`"))
    }
    let reqs = f.transport.requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
    #expect(!reqs.contains("POST /v1/bundleIdCapabilities"))
    #expect(reqs.suffix(3).map { $0.split(separator: " ")[0] } == ["GET", "DELETE", "POST"])
}

/// An absolute entitlements path (a Tauri overlay's `macos.entitlements`) is read as is, not joined to the project directory;
/// the entitlements' content reaches the capability gate.
@Test func absoluteEntitlementsPathIsReadAsIs() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [ageRange: true], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())), absoluteEntitlements: true)
    #expect(try f.config.platform(.ios).entitlements?.hasPrefix("/") == true)
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.stage == .sign); #expect(e.cause.contains(ageRange)) }
}

/// A relative path (xless.yml) stays relative to the project directory.
@Test func relativeEntitlementsPathIsProjectRelative() async throws {
    let f = try SignFixture(profileEntitlements: teamProfile())
    #expect(try f.config.platform(.ios).entitlements == "ios.entitlements")
    do { _ = try await f.run(); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.cause.contains("rcodesign")) }   // read, past every check; only the fake Mach-O fails
}

@Test func macAppStoreSignAsksForAMacAppStoreProfileAndEmbedsItInContents() async throws {
    // Arrange: a macOS app signed for the App Store; ASC has no profile yet, so one is created.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sign-mac-\(UUID())", isDirectory: true)
    let input = root.appendingPathComponent("final/X.app", isDirectory: true)
    let outputDir = root.appendingPathComponent("signed", isDirectory: true)
    try FileManager.default.createDirectory(at: input.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    try Plist.write(["CFBundleExecutable": "X", "CFBundleIdentifier": "a.b"], to: input.appendingPathComponent("Contents/Info.plist"), stage: .sign)
    try Data("not a Mach-O".utf8).write(to: input.appendingPathComponent("Contents/MacOS/X"))
    defer { try? FileManager.default.removeItem(at: root) }
    let config = try ProjectConfig.parse(yaml: """
    bundleID: a.b
    teamID: ABCDE12345
    version: "1.0"
    build: 1
    platforms:
      macos: { minimumOS: "14.0", product: X, distribution: app-store }
    """)
    let key = try SigningKey.generate()
    let profile = try fakeProfile(["com.apple.application-identifier": "ABCDE12345.a.b", "com.apple.developer.team-identifier": "ABCDE12345"])
    let transport = MockTransport([
        (200, #"{"data":[\#(certJSON(id: "C1", der: try selfSigned(key)))]}"#),
        (200, #"{"data":[{"type":"bundleIds","id":"B1","attributes":{"identifier":"a.b","platform":"UNIVERSAL"}}]}"#),
        (200, #"{"data":[]}"#),
        (201, #"{"data":{"type":"profiles","id":"P1","attributes":{"profileContent":"\#(profile.base64EncodedString())"}}}"#),
    ])

    // Act
    let app = try await SignStage.run(input: input, outputDir: outputDir, platform: .macos, config: config, project: root,
                                      secrets: Secrets(env: ["XLESS_DIST_KEY": key.pem]),
                                      client: ASCClient(credentials: testCreds, transport: transport, sleep: { _ in }),
                                      manifest: nil, codesign: { _ in })

    // Assert
    let list = transport.requests[2].url!.absoluteString
    #expect(list.contains("filter%5BprofileType%5D=MAC_APP_STORE") && list.contains("filter%5Bname%5D=xless%20a.b%20MAC_APP_STORE"))
    #expect(String(decoding: transport.requests[3].httpBody!, as: UTF8.self).contains("\"profileType\":\"MAC_APP_STORE\""))
    #expect(try Data(contentsOf: app.appendingPathComponent("Contents/embedded.provisionprofile")) == profile)
}

/// Asks App Store Connect as `inner` answers, and does something before the first answer.
private final class Meanwhile: HTTPTransport, @unchecked Sendable {
    let inner: MockTransport, act: () throws -> Void
    private var done = false
    init(_ inner: MockTransport, act: @escaping () throws -> Void) { self.inner = inner; self.act = act }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if !done { done = true; try act() }
        return try await inner.send(request)
    }
}

/// What a build left running still has the finalized app in reach.
@Test func whatIsSignedIsACopyThatWasLookedAt() async throws {
    let f = try SignFixture(profileEntitlements: teamProfile())
    defer { try? FileManager.default.removeItem(at: f.project.deletingLastPathComponent()) }
    let transport = Meanwhile(f.transport) { try Plist.write(["CFBundleExecutable": "Y"], to: f.input.appendingPathComponent("Info.plist"), stage: .sign) }
    let signed = try await SignStage.run(input: f.input, outputDir: f.outputDir, platform: .ios, config: f.config, project: f.project,
                                         secrets: Secrets(env: ["XLESS_DIST_KEY": f.key.pem]), client: ASCClient(credentials: testCreds, transport: transport, sleep: { _ in }),
                                         manifest: nil, codesign: { _ in })
    #expect(try Plist.read(signed.appendingPathComponent("Info.plist"), stage: .sign)["CFBundleExecutable"] as? String == "X")
}

@Test(arguments: ["embedded.mobileprovision", "Frameworks"])
func anAppThatLeadsOutOfItselfIsNotSigned(_ name: String) async throws {
    let f = try SignFixture(profileEntitlements: teamProfile())
    defer { try? FileManager.default.removeItem(at: f.project.deletingLastPathComponent()) }
    let own = f.project.appendingPathComponent("own")
    try Data("mine".utf8).write(to: own)
    try FileManager.default.createSymbolicLink(at: f.input.appendingPathComponent(name), withDestinationURL: own)
    await #expect(throws: XlessError.self) {
        try await SignStage.run(input: f.input, outputDir: f.outputDir, platform: .ios, config: f.config, project: f.project,
                                secrets: Secrets(env: ["XLESS_DIST_KEY": f.key.pem]), client: ASCClient(credentials: testCreds, transport: f.transport, sleep: { _ in }),
                                manifest: nil, codesign: { _ in })
    }
    #expect(try String(contentsOf: own, encoding: .utf8) == "mine")
    #expect(f.leftApps.isEmpty && f.transport.requests.isEmpty)
}

/// A link that the app may have: its profile goes in its place, not where it leads.
@Test(arguments: ["X", "gone", "Info.plist"])
func theProfileIsWrittenThroughNoLink(_ target: String) async throws {
    let f = try SignFixture(profileEntitlements: teamProfile())
    defer { try? FileManager.default.removeItem(at: f.project.deletingLastPathComponent()) }
    try FileManager.default.createSymbolicLink(atPath: f.input.appendingPathComponent("embedded.mobileprovision").path, withDestinationPath: target)
    let before = try? Data(contentsOf: f.input.appendingPathComponent(target))
    let signed = try await SignStage.run(input: f.input, outputDir: f.outputDir, platform: .ios, config: f.config, project: f.project,
                                         secrets: Secrets(env: ["XLESS_DIST_KEY": f.key.pem]), client: ASCClient(credentials: testCreds, transport: f.transport, sleep: { _ in }),
                                         manifest: nil, codesign: { _ in })
    #expect((try? Data(contentsOf: signed.appendingPathComponent(target))) == before)
    #expect(try Entitlements.extract(fromProfile: Data(contentsOf: signed.appendingPathComponent("embedded.mobileprovision"))).isEmpty == false)
}

// MARK: Portal-only capabilities through a kept Apple ID session (#241)

final class SaidLines: @unchecked Sendable { var lines: [String] = [] }

final class FakePortalEnabler: PortalCapabilityEnabling, @unchecked Sendable {
    var calls: [[PortalCapabilityNeed]] = []
    var reply: Result<PortalEnabling, XlessError>
    init(_ reply: Result<PortalEnabling, XlessError>) { self.reply = reply }
    func enable(_ needs: [PortalCapabilityNeed]) async throws -> PortalEnabling {
        calls.append(needs)
        return try reply.get()
    }
}

let memoryKey = "com.apple.developer.kernel.increased-memory-limit"

@Test func portalOnlyKeyIsEnabledThroughTheKeptSessionAndTheProfileRefreshedOnce() async throws {
    var granted = teamProfile(); granted[memoryKey] = true
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let stale = try fakeProfile(teamProfile()).base64EncodedString()
    // The first plan replaces the profile that lacks the key (R13); after the enable, the second plan replaces it once more.
    let secondPlan: [(Int, String)] = [(200, #"{"data":[{"type":"bundleIds","id":"B1","attributes":{"identifier":"a.b","platform":"UNIVERSAL"}}]}"#)]
        + usedProfile(stale, id: "P2") + (try refreshSteps(fresh: granted))
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [memoryKey: true],
                            tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())) + secondPlan)
    let memory = try #require(Capabilities.portalOnly(key: memoryKey))
    let fake = FakePortalEnabler(.success(.enabled([PortalCapabilityNeed(bundleID: "a.b", capabilities: [memory])])))
    let said = SaidLines()
    do { _ = try await f.run(portal: fake, said: said); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.cause.contains("rcodesign"), "\(e)") }   // past every entitlement check
    #expect(fake.calls == [[PortalCapabilityNeed(bundleID: "a.b", capabilities: [memory])]])
    let reqs = f.transport.requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
    #expect(reqs.filter { $0.hasPrefix("DELETE ") }.count == 2)
    #expect(reqs.filter { $0 == "POST /v1/profiles" }.count == 2)
    #expect(!reqs.contains("POST /v1/bundleIdCapabilities"))
    #expect(said.lines.contains("xless: sign: enabled INCREASED_MEMORY_LIMIT (Increased Memory Limit) on a.b through the kept Apple ID web session"), "\(said.lines)")
    #expect(f.leftApps.isEmpty)
}

@Test func withoutAKeptSessionTheRefusalNamesTheCommand() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [memoryKey: true], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())))
    let fake = FakePortalEnabler(.success(.noSession("no Apple ID session is kept")))
    let said = SaidLines()
    do { _ = try await f.run(portal: fake, said: said); Issue.record("expected throw") }
    catch let e as XlessError {
        #expect(e.cause.contains("'\(memoryKey)' is not granted by the provisioning profile"))
        #expect(e.fix.contains("`xless bundle-ids capabilities a.b enable INCREASED_MEMORY_LIMIT`") && e.fix.contains("xless auth login --keep"), "\(e.fix)")
    }
    #expect(fake.calls.count == 1)
    #expect(f.transport.requests.map { $0.httpMethod ?? "" }.suffix(3) == ["GET", "DELETE", "POST"])
    #expect(said.lines.contains { $0.hasPrefix("note: no Apple ID session is kept; INCREASED_MEMORY_LIMIT (Increased Memory Limit) on a.b not enabled through the Apple ID web session") }, "\(said.lines)")
}

@Test func aRefusedPortalEnableStopsSignWithApplesAnswer() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [memoryKey: true], tail: usedProfile(old) + (try refreshSteps(fresh: teamProfile())))
    let fake = FakePortalEnabler(.failure(XlessError(.sign, "enabling INCREASED_MEMORY_LIMIT (Increased Memory Limit) on a.b through the kept Apple ID web session failed: the developer portal answered HTTP 409", fix: "x")))
    do { _ = try await f.run(portal: fake); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.stage == .sign); #expect(e.cause.contains("HTTP 409"), "\(e)") }
    #expect(fake.calls.count == 1)
    #expect(f.leftApps.isEmpty)
}

@Test func noProvisioningUpdatesNeverOpensTheWebSession() async throws {
    let old = try fakeProfile(teamProfile()).base64EncodedString()
    let f = try SignFixture(profileEntitlements: teamProfile(), userEntitlements: [memoryKey: true], tail: usedProfile(old))
    let fake = FakePortalEnabler(.success(.enabled([])))
    do { _ = try await f.run(portal: fake, updatesOff: "--no-provisioning-updates"); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.code == XlessError.provisioningNeeded, "\(e)") }
    #expect(fake.calls.isEmpty)
    #expect(f.transport.requests.allSatisfy { $0.httpMethod == "GET" })
}

@Test func aGrantedPortalOnlyKeyNeedsNoSession() async throws {
    var granted = teamProfile(); granted[memoryKey] = true
    let f = try SignFixture(profileEntitlements: granted, userEntitlements: [memoryKey: true])
    let fake = FakePortalEnabler(.success(.enabled([])))
    do { _ = try await f.run(portal: fake); Issue.record("expected throw") }
    catch let e as XlessError { #expect(e.cause.contains("rcodesign"), "\(e)") }
    #expect(fake.calls.isEmpty)
    #expect(f.transport.requests.allSatisfy { $0.httpMethod == "GET" })
}
