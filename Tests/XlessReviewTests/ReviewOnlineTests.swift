import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import XlessASC
import XlessStore
@testable import XlessReview

/// Answers by path (any host); unknown paths 404. A path routed to status 0 fails as a network error.
final class Paths: HTTPTransport, @unchecked Sendable {
    struct Down: Error {}
    let routes: [String: (Int, String)]
    private let lock = NSLock()
    private(set) var asked: [String] = []
    init(_ routes: [String: (Int, String)]) { self.routes = routes }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        lock.withLock { asked.append(path) }
        let (status, body) = routes[path] ?? (404, #"{"errors":[{"status":"404","code":"NOT_FOUND","title":"not found"}]}"#)
        if status == 0 { throw Down() }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func resources(_ t: Paths) -> ASCResources {
    let creds = ASCCredentials(keyID: "KEY123", issuerID: "iss-1", privateKeyPEM: P256.Signing.PrivateKey().pemRepresentation)
    return ASCResources(client: ASCClient(credentials: creds, transport: t, sleep: { _ in }))
}

private let appJSON = #"{"data":[{"type":"apps","id":"123","attributes":{"bundleId":"com.example.hello","name":"Hello","primaryLocale":"en-US"}}],"links":{"self":"x"}}"#
private func builds(_ items: [String]) -> String {
    #"{"data":[\#(items.joined(separator: ","))],"included":[{"type":"preReleaseVersions","id":"PRV1","attributes":{"version":"1.2","platform":"IOS"}},{"type":"apps","id":"123","attributes":{"bundleId":"com.example.hello","name":"Hello"}}],"links":{"self":"x"}}"#
}
private func build(state: String = "VALID", encryption: String = "false", expired: Bool = false) -> String {
    #"{"type":"builds","id":"B1","attributes":{"version":"42","processingState":"\#(state)","expired":\#(expired),"usesNonExemptEncryption":\#(encryption)},"relationships":{"preReleaseVersion":{"data":{"type":"preReleaseVersions","id":"PRV1"}},"app":{"data":{"type":"apps","id":"123"}}}}"#
}

@Test func theListingsURLsMustAnswer() async {
    var m = cleanManifest()
    m.locales["fr-FR"] = LocaleListing(privacyURL: "https://example.com/privacy", supportURL: "https://example.com/aide")
    let t = Paths(["/privacy": (200, "ok"), "/support": (200, "ok"), "/aide": (404, "")])
    let found = await ReviewOnline.urls(m, name: "appstore", transport: t)
    #expect(found.map(\.rule) == ["url-unreachable"])
    #expect(found.first?.path == "appstore/fr-FR/support_url.txt" && found.first?.message.contains("404") == true)
    #expect(t.asked.filter { $0 == "/privacy" }.count == 1, "each URL is asked once")
    let fine = Paths(["/privacy": (200, "ok"), "/support": (200, "ok"), "/aide": (200, "ok")])
    #expect(await ReviewOnline.urls(m, name: "appstore", transport: fine).isEmpty)
    let down = Paths(["/privacy": (0, ""), "/support": (200, "ok"), "/aide": (200, "ok")])
    #expect(await ReviewOnline.urls(m, name: "appstore", transport: down).map(\.path) == ["appstore/en-US/privacy_url.txt"])
}

@Test func theBuildOnAppStoreConnect() async throws {
    let b = TestBundle().bundle
    let valid = Paths(["/v1/apps": (200, appJSON), "/v1/builds": (200, builds([build()]))])
    #expect(try await ReviewOnline.build(b, resources: resources(valid)).isEmpty)
    let processing = Paths(["/v1/apps": (200, appJSON), "/v1/builds": (200, builds([build(state: "PROCESSING")]))])
    #expect(try await ReviewOnline.build(b, resources: resources(processing)).map(\.severity) == [.warning])
    let invalid = Paths(["/v1/apps": (200, appJSON), "/v1/builds": (200, builds([build(state: "INVALID")]))])
    #expect(try await ReviewOnline.build(b, resources: resources(invalid)).map(\.rule) == ["build-state"])
    let unanswered = Paths(["/v1/apps": (200, appJSON), "/v1/builds": (200, builds([build(encryption: "null")]))])
    let found = try await ReviewOnline.build(b, resources: resources(unanswered))
    #expect(found.map(\.severity) == [.error] && found.first?.message.contains("export compliance") == true)
    let none = Paths(["/v1/apps": (200, appJSON), "/v1/builds": (200, builds([]))])
    #expect(try await ReviewOnline.build(b, resources: resources(none)).first?.message.contains("is not on App Store Connect") == true)
    let noApp = Paths(["/v1/apps": (200, #"{"data":[],"links":{"self":"x"}}"#)])
    #expect(try await ReviewOnline.build(b, resources: resources(noApp)).first?.message.contains("no app com.example.hello") == true)
}
