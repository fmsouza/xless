import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XlessCore
@testable import XlessAppleID

/// A bundle ID as `v1/bundleIds/{id}?include=bundleIdCapabilities…` answers (the shape App Store Connect CLI recorded:
/// the capability relationship's `meta.paging` is `{total: 0, limit: 50}` next to the items).
func bundleDocument(groups: [String]? = ["GRP1"], groupsEnabled: Bool = true, containers: [String]? = nil) -> [String: Any] {
    var refs: [[String: Any]] = [["type": "bundleIdCapabilities", "id": "B1_PUSH"]]
    var included: [[String: Any]] = [[
        "type": "bundleIdCapabilities", "id": "B1_PUSH",
        "attributes": ["enabled": true, "settings": [], "editable": true],
        "relationships": ["capability": ["data": ["type": "capabilities", "id": "PUSH_NOTIFICATIONS"]]],
    ], [
        "type": "bundleIdCapabilities", "id": "B1_PAY",
        "attributes": ["enabled": true, "settings": [["key": "X", "options": [["key": "Y", "enabled": true]]]]],
        "relationships": ["capability": ["data": ["type": "capabilities", "id": "APPLE_PAY"]],
                          "merchantIds": ["data": [["type": "merchantIds", "id": "M1"]], "meta": ["paging": ["total": 0, "limit": 2147483647]]]],
    ]]
    refs.append(["type": "bundleIdCapabilities", "id": "B1_PAY"])
    if let groups {
        refs.append(["type": "bundleIdCapabilities", "id": "B1_APP_GROUPS"])
        included.append(["type": "bundleIdCapabilities", "id": "B1_APP_GROUPS",
                         "attributes": ["enabled": groupsEnabled, "settings": []],
                         "relationships": ["capability": ["data": ["type": "capabilities", "id": "APP_GROUPS"]],
                                           "appGroups": ["data": groups.map { ["type": "appGroups", "id": $0] },
                                                         "meta": ["paging": ["total": 0, "limit": 2147483647]]]]])
    }
    if let containers {
        refs.append(["type": "bundleIdCapabilities", "id": "B1_ICLOUD"])
        included.append(["type": "bundleIdCapabilities", "id": "B1_ICLOUD",
                         "attributes": ["enabled": true, "settings": [["key": "ICLOUD_VERSION", "options": [["key": "XCODE_6", "enabled": true]]]]],
                         "relationships": ["capability": ["data": ["type": "capabilities", "id": "ICLOUD"]],
                                           "cloudContainers": ["data": containers.map { ["type": "cloudContainers", "id": $0] }]]])
    }
    return ["data": ["type": "bundleIds", "id": "B1",
                     "attributes": ["identifier": "com.example.app", "name": "Example", "platform": "IOS", "seedId": "ABCDE12345",
                                    "~permissions.edit": true],
                     "relationships": ["bundleIdCapabilities": ["data": refs, "meta": ["paging": ["total": 0, "limit": 50]]]]],
            "included": included]
}

final class PortalBundleIDsTests: XCTestCase {
    let bundle = PortalBundleID(id: "B1", identifier: "com.example.app", name: "Example", platform: "IOS")

    func json(_ data: Data) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }

    func capabilities(_ body: [String: Any]) -> [[String: Any]] {
        (((body["data"] as? [String: Any])?["relationships"] as? [String: Any])?["bundleIdCapabilities"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
    }

    func capability(_ caps: [[String: Any]], _ type: String) -> [String: Any]? { caps.first { PortalBundleIDs.capabilityType($0) == type } }

    func testReadsWhatTheCapabilityLinks() throws {
        XCTAssertEqual(try PortalBundleIDs.state(document: bundleDocument(groups: ["GRP1", "GRP2"]), kind: .appGroup, bundle: "com.example.app"),
                       LinkedState(present: true, enabled: true, ids: ["GRP1", "GRP2"]))
        XCTAssertEqual(try PortalBundleIDs.state(document: bundleDocument(groups: nil), kind: .appGroup, bundle: "x"),
                       LinkedState(present: false, enabled: false, ids: []))
        XCTAssertEqual(try PortalBundleIDs.state(document: bundleDocument(containers: ["C1"]), kind: .cloudContainer, bundle: "x").ids, ["C1"])
    }

    func testThePatchChangesOnlyTheGroupsAndKeepsEveryOtherCapability() throws {
        let body = try json(PortalBundleIDs.patchBody(document: bundleDocument(groups: ["GRP1"], containers: ["C1"]), kind: .appGroup,
                                                      ids: ["GRP1", "GRP2"], enabled: true, teamID: "ABCDE12345", bundle: "com.example.app"))
        let data = try XCTUnwrap(body["data"] as? [String: Any])
        XCTAssertEqual(data["id"] as? String, "B1")
        XCTAssertEqual(data["type"] as? String, "bundleIds")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["teamId"] as? String, "ABCDE12345")
        XCTAssertEqual(attributes["identifier"] as? String, "com.example.app")
        XCTAssertNil(attributes["~permissions.edit"])
        let caps = capabilities(body)
        XCTAssertEqual(caps.map { $0["id"] as? String }, ["B1_PUSH", "B1_PAY", "B1_APP_GROUPS", "B1_ICLOUD"])
        // Only enabled and settings go back; the other relationships as Apple sent them.
        XCTAssertEqual((capability(caps, "PUSH_NOTIFICATIONS")?["attributes"] as? [String: Any])?.keys.sorted(), ["enabled", "settings"])
        let pay = try XCTUnwrap(capability(caps, "APPLE_PAY"))
        XCTAssertEqual((((pay["relationships"] as? [String: Any])?["merchantIds"] as? [String: Any])?["data"] as? [[String: Any]])?.first?["id"] as? String, "M1")
        XCTAssertEqual(((pay["attributes"] as? [String: Any])?["settings"] as? [[String: Any]])?.first?["key"] as? String, "X")
        let icloud = try XCTUnwrap(capability(caps, "ICLOUD"))
        XCTAssertEqual((((icloud["relationships"] as? [String: Any])?["cloudContainers"] as? [String: Any])?["data"] as? [[String: Any]])?.count, 1)
        let groups = try XCTUnwrap(capability(caps, "APP_GROUPS"))
        XCTAssertEqual(((groups["attributes"] as? [String: Any])?["enabled"] as? NSNumber)?.boolValue, true)
        XCTAssertEqual((((groups["relationships"] as? [String: Any])?["appGroups"] as? [String: Any])?["data"] as? [[String: String]]),
                       [["type": "appGroups", "id": "GRP1"], ["type": "appGroups", "id": "GRP2"]])
    }

    func testTheICloudPatchChangesOnlyTheContainersAndKeepsItsSetting() throws {
        let raw = try PortalBundleIDs.patchBody(document: bundleDocument(groups: ["GRP1"], containers: ["C1"]), kind: .cloudContainer,
                                                ids: ["C1", "C2"], enabled: true, teamID: "ABCDE12345", bundle: "com.example.app")
        let text = String(decoding: raw, as: UTF8.self)
        // Booleans read from Apple's JSON go back as JSON booleans, not numbers.
        XCTAssertTrue(text.contains(#""enabled":true"#), text)
        XCTAssertFalse(text.contains(#""enabled":1"#), text)
        let caps = capabilities(try json(raw))
        let icloud = try XCTUnwrap(capability(caps, "ICLOUD"))
        XCTAssertEqual((((icloud["relationships"] as? [String: Any])?["cloudContainers"] as? [String: Any])?["data"] as? [[String: String]]),
                       [["type": "cloudContainers", "id": "C1"], ["type": "cloudContainers", "id": "C2"]])
        XCTAssertEqual(((icloud["attributes"] as? [String: Any])?["settings"] as? [[String: Any]])?.first?["key"] as? String, "ICLOUD_VERSION")
        let groups = try XCTUnwrap(capability(caps, "APP_GROUPS"))
        XCTAssertEqual((((groups["relationships"] as? [String: Any])?["appGroups"] as? [String: Any])?["data"] as? [[String: Any]])?.count, 1)
    }

    func testAMissingAppGroupsCapabilityIsAddedButAMissingICloudOneIsRefused() throws {
        let body = try json(PortalBundleIDs.patchBody(document: bundleDocument(groups: nil), kind: .appGroup, ids: ["GRP9"], enabled: true,
                                                      teamID: "ABCDE12345", bundle: "com.example.app"))
        let added = try XCTUnwrap(capability(capabilities(body), "APP_GROUPS"))
        XCTAssertNil(added["id"])
        XCTAssertEqual(((added["attributes"] as? [String: Any])?["enabled"] as? NSNumber)?.boolValue, true)
        XCTAssertThrowsError(try PortalBundleIDs.patchBody(document: bundleDocument(), kind: .cloudContainer, ids: ["C1"], enabled: true,
                                                           teamID: "ABCDE12345", bundle: "com.example.app")) {
            XCTAssertTrue(($0 as? XlessError)?.fix.contains("xless bundle-ids capabilities com.example.app enable ICLOUD") ?? false, "\($0)")
        }
    }

    func testAnIncompleteCapabilityListIsNeverWrittenBack() throws {
        var doc = bundleDocument()
        var data = doc["data"] as! [String: Any]
        data["relationships"] = ["bundleIdCapabilities": ["links": ["related": "https://x"]]]
        doc["data"] = data
        XCTAssertThrowsError(try PortalBundleIDs.patchBody(document: doc, kind: .appGroup, ids: [], enabled: true, teamID: "T", bundle: "com.example.app")) {
            XCTAssertTrue(($0 as? XlessError)?.cause.contains("nothing was sent") ?? false, "\($0)")
        }
        data["relationships"] = ["bundleIdCapabilities": ["data": [["type": "bundleIdCapabilities", "id": "B1_PUSH"]], "links": ["next": "https://x?cursor=2"]]]
        doc["data"] = data
        XCTAssertThrowsError(try PortalBundleIDs.state(document: doc, kind: .appGroup, bundle: "b"))
        data["relationships"] = ["bundleIdCapabilities": ["data": [["type": "bundleIdCapabilities", "id": "B1_PUSH"]], "meta": ["paging": ["total": 7, "limit": 50]]]]
        doc["data"] = data
        XCTAssertThrowsError(try PortalBundleIDs.state(document: doc, kind: .appGroup, bundle: "b"))
        data["relationships"] = ["bundleIdCapabilities": ["data": [["type": "bundleIdCapabilities", "id": "UNKNOWN"]]]]
        doc["data"] = data
        XCTAssertThrowsError(try PortalBundleIDs.state(document: doc, kind: .appGroup, bundle: "b"))
    }

    func testResolvesABundleIdentifierExactly() async throws {
        let (portal, mock) = makePortal { _ in
            .json(200, ["data": [["type": "bundleIds", "id": "B2", "attributes": ["identifier": "com.example.app.widget", "name": "W"]],
                                 ["type": "bundleIds", "id": "B1", "attributes": ["identifier": "com.example.app", "name": "Example", "platform": "IOS"]]]])
        }
        let resolved = try await PortalBundleIDs(portal: portal).resolve("com.example.app")
        XCTAssertEqual(resolved, bundle)
        let body = try json(XCTUnwrap(mock.requests.first?.httpBody))
        XCTAssertEqual(body["urlEncodedQueryParams"] as? String, "fields%5BbundleIds%5D=name%2Cidentifier%2Cplatform&filter%5Bidentifier%5D=com.example.app&limit=200")
        do { _ = try await PortalBundleIDs(portal: portal).resolve("com.example.other"); XCTFail("expected an error") } catch let e as XlessError {
            XCTAssertEqual(e.cause, "the team has no bundle ID com.example.other")
        }
    }

    /// A portal that serves `document` for the bundle ID and applies a PATCH's App Groups to it.
    func portalApplyingPatches(_ initial: [String: Any], patchStatus: Int = 200) -> (PortalWebClient, MockTransport) {
        let doc = Box(initial)
        return makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.url!.lastPathComponent == "assignApplicationGroupToAppId.action" {
                doc.value = bundleDocument(groups: formFields(r).filter { $0.0 == "applicationGroups" }.map(\.1))
                return .json(200, ["resultCode": 0])
            }
            if r.httpMethod == "PATCH" {
                guard patchStatus == 200 else { return .json(patchStatus, ["errors": [["title": "Not Found"]]]) }
                let body = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: Any]
                let caps = (((body["data"] as! [String: Any])["relationships"] as! [String: Any])["bundleIdCapabilities"] as! [String: Any])["data"] as! [[String: Any]]
                let groups = caps.first { PortalBundleIDs.capabilityType($0) == "APP_GROUPS" }
                let ids = (((groups?["relationships"] as? [String: Any])?["appGroups"] as? [String: Any])?["data"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
                doc.value = bundleDocument(groups: ids)
                return .json(200, ["data": ["type": "bundleIds", "id": "B1"]])
            }
            return .json(200, doc.value)
        }
    }

    func testAssignsThroughAPatchAndChecksTheResult() async throws {
        let (portal, mock) = portalApplyingPatches(bundleDocument(groups: ["GRP1"]))
        let after = try await PortalBundleIDs(portal: portal).setLinked(.appGroup, ids: ["GRP1", "GRP2"], enabled: true, on: bundle)
        XCTAssertEqual(after.ids, ["GRP1", "GRP2"])
        let patch = try XCTUnwrap(mock.requests.first { $0.httpMethod == "PATCH" })
        XCTAssertEqual(patch.url!.absoluteString, "https://developer.apple.com/services-account/v1/bundleIds/B1")
        XCTAssertEqual(patch.header("csrf"), "t")
        XCTAssertEqual(mock.requests.filter { $0.httpMethod == "PATCH" }.count, 1)
        let read = try json(XCTUnwrap(mock.requests.first?.httpBody))
        XCTAssertTrue((read["urlEncodedQueryParams"] as? String)?.contains("bundleIdCapabilities.appGroups") ?? false)
    }

    func testFallsBackToTheAssignActionWhenThePatchIsRefusedAsAbsent() async throws {
        let (portal, mock) = portalApplyingPatches(bundleDocument(groups: ["GRP1"]), patchStatus: 404)
        let after = try await PortalBundleIDs(portal: portal).setLinked(.appGroup, ids: ["GRP1", "GRP2"], enabled: true, on: bundle)
        XCTAssertEqual(after.ids, ["GRP1", "GRP2"])
        let post = try XCTUnwrap(mock.requests.first { $0.url!.lastPathComponent == "assignApplicationGroupToAppId.action" })
        XCTAssertEqual(formFields(post).map(\.0), ["appIdId", "displayId", "applicationGroups", "applicationGroups", "teamId"])
        XCTAssertEqual(formValue(post, "appIdId"), "B1")
    }

    func testResolvesABundleIDByItsID() async throws {
        let (portal, mock) = makePortal { _ in .json(200, ["data": ["type": "bundleIds", "id": "B1", "attributes": ["identifier": "com.example.app", "name": "Example", "platform": "IOS"]]]) }
        let resolved = try await PortalBundleIDs(portal: portal).resolve("B1")
        XCTAssertEqual(resolved, bundle)
        XCTAssertEqual(mock.requests.first?.url?.absoluteString, "https://developer.apple.com/services-account/v1/bundleIds/B1")
    }

    func testAssignsContainersThroughTheActionPostWhenThePatchIsRefusedAsAbsent() async throws {
        let doc = Box(bundleDocument(groups: nil, containers: ["C1"]))
        let (portal, mock) = makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.url!.lastPathComponent == "assignCloudContainerToAppId.action" {
                doc.value = bundleDocument(groups: nil, containers: formFields(r).filter { $0.0 == "cloudContainers" }.map(\.1))
                return .json(200, ["resultCode": 0])
            }
            if r.httpMethod == "PATCH" { return .json(405, [:]) }
            return .json(200, doc.value)
        }
        let after = try await PortalBundleIDs(portal: portal).setLinked(.cloudContainer, ids: ["C1", "C2"], enabled: true, on: bundle)
        XCTAssertEqual(after.ids, ["C1", "C2"])
        let post = try XCTUnwrap(mock.requests.first { $0.url!.lastPathComponent == "assignCloudContainerToAppId.action" })
        XCTAssertEqual(formFields(post).map(\.0), ["appIdId", "cloudContainers", "cloudContainers", "teamId"])
    }

    func testAServerErrorIsSettledByReadingTheBundleIDAgain() async throws {
        let applied = Box(false)
        let (portal, mock) = makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.httpMethod == "PATCH" { applied.value = true; return .json(502, [:]) }
            return .json(200, bundleDocument(groups: applied.value ? ["GRP1", "GRP2"] : ["GRP1"]))
        }
        let after = try await PortalBundleIDs(portal: portal).setLinked(.appGroup, ids: ["GRP1", "GRP2"], enabled: true, on: bundle)
        XCTAssertEqual(after.ids, ["GRP1", "GRP2"])
        XCTAssertEqual(mock.requests.filter { $0.httpMethod == "PATCH" }.count, 1)
        XCTAssertFalse(mock.requests.contains { $0.url!.lastPathComponent.hasSuffix("ToAppId.action") })

        let (unchanged, _) = makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.httpMethod == "PATCH" { return .json(503, [:]) }
            return .json(200, bundleDocument(groups: ["GRP1"]))
        }
        do { _ = try await PortalBundleIDs(portal: unchanged).setLinked(.appGroup, ids: ["GRP1", "GRP2"], enabled: true, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("HTTP 503 to PATCH"), e.cause) }
    }

    func testAPatchThatDidNotTakeIsAnError() async {
        let (portal, _) = makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.httpMethod == "PATCH" { return .json(200, [:]) }
            return .json(200, bundleDocument(groups: ["GRP1"]))
        }
        do { _ = try await PortalBundleIDs(portal: portal).setLinked(.appGroup, ids: ["GRP1", "GRP2"], enabled: true, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError {
            XCTAssertTrue(e.cause.contains("now lists GRP1 instead of GRP1, GRP2"), e.cause)
        } catch { XCTFail("\(error)") }
    }

    func testAForbiddenPatchIsNotRetriedAnotherWay() async {
        let (portal, mock) = portalApplyingPatches(bundleDocument(groups: ["GRP1"]), patchStatus: 403)
        do { _ = try await PortalBundleIDs(portal: portal).setLinked(.appGroup, ids: ["GRP2"], enabled: true, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("HTTP 403 to PATCH /services-account/v1/bundleIds/B1"), e.cause) } catch { XCTFail("\(error)") }
        XCTAssertFalse(mock.requests.contains { $0.url!.lastPathComponent == "assignApplicationGroupToAppId.action" })
    }

    // MARK: Enabling a portal-only capability (#241)

    /// `bundleDocument` with one more capability, `B1_<type>`, enabled or not.
    func documentWith(_ type: String, enabled: Bool, groups: [String]? = ["GRP1"], containers: [String]? = nil) -> [String: Any] {
        var doc = bundleDocument(groups: groups, containers: containers)
        var data = doc["data"] as! [String: Any]
        var relationships = data["relationships"] as! [String: Any]
        var list = relationships["bundleIdCapabilities"] as! [String: Any]
        list["data"] = (list["data"] as! [[String: Any]]) + [["type": "bundleIdCapabilities", "id": "B1_\(type)"]]
        relationships["bundleIdCapabilities"] = list
        data["relationships"] = relationships
        doc["data"] = data
        doc["included"] = (doc["included"] as! [[String: Any]]) + [[
            "type": "bundleIdCapabilities", "id": "B1_\(type)",
            "attributes": ["enabled": enabled, "settings": [], "editable": true],
            "relationships": ["capability": ["data": ["type": "capabilities", "id": type]]],
        ]]
        return doc
    }

    func testEnablingAPortalCapabilityAddsItAndSendsEveryOtherBackUnchanged() throws {
        let doc = bundleDocument(groups: ["GRP1"], containers: ["C1"])
        let raw = try PortalBundleIDs.enableBody(document: doc, capabilityID: "INCREASED_MEMORY_LIMIT", teamID: "ABCDE12345", bundle: "com.example.app")
        let text = String(decoding: raw, as: UTF8.self)
        XCTAssertTrue(text.contains(#""enabled":true"#), text)
        XCTAssertFalse(text.contains(#""enabled":1"#), text)
        let body = try json(raw)
        let data = try XCTUnwrap(body["data"] as? [String: Any])
        XCTAssertEqual(data["id"] as? String, "B1")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["teamId"] as? String, "ABCDE12345")
        XCTAssertNil(attributes["~permissions.edit"])
        let caps = capabilities(body)
        XCTAssertEqual(caps.map { $0["id"] as? String }, ["B1_PUSH", "B1_PAY", "B1_APP_GROUPS", "B1_ICLOUD", nil])
        // The four Apple sent go back unchanged: the same relationships, only their writable attributes.
        let included = try XCTUnwrap(doc["included"] as? [[String: Any]])
        for cap in caps.prefix(4) {
            let original = try XCTUnwrap(included.first { $0["id"] as? String == cap["id"] as? String })
            XCTAssertTrue(NSDictionary(dictionary: cap["relationships"] as? [String: Any] ?? [:]).isEqual(to: original["relationships"] as? [String: Any] ?? [:]), "\(cap)")
            let writable = (original["attributes"] as? [String: Any] ?? [:]).filter { $0.key == "enabled" || $0.key == "settings" }
            XCTAssertTrue(NSDictionary(dictionary: cap["attributes"] as? [String: Any] ?? [:]).isEqual(to: writable), "\(cap)")
        }
        XCTAssertNil((capability(caps, "PUSH_NOTIFICATIONS")?["attributes"] as? [String: Any])?["editable"])
        XCTAssertEqual(((capability(caps, "APPLE_PAY")?["attributes"] as? [String: Any])?["settings"] as? [[String: Any]])?.first?["key"] as? String, "X")
        XCTAssertEqual(((capability(caps, "ICLOUD")?["attributes"] as? [String: Any])?["settings"] as? [[String: Any]])?.first?["key"] as? String, "ICLOUD_VERSION")
        XCTAssertEqual((((capability(caps, "APP_GROUPS")?["relationships"] as? [String: Any])?["appGroups"] as? [String: Any])?["data"] as? [[String: Any]])?.first?["id"] as? String, "GRP1")
        XCTAssertEqual((((capability(caps, "APPLE_PAY")?["relationships"] as? [String: Any])?["merchantIds"] as? [String: Any])?["data"] as? [[String: Any]])?.first?["id"] as? String, "M1")
        // The new one: the capability, enabled, no setting, no id.
        let added = try XCTUnwrap(caps.last)
        XCTAssertEqual(PortalBundleIDs.capabilityType(added), "INCREASED_MEMORY_LIMIT")
        XCTAssertEqual(added["type"] as? String, "bundleIdCapabilities")
        let addedAttributes = try XCTUnwrap(added["attributes"] as? [String: Any])
        XCTAssertEqual(addedAttributes.keys.sorted(), ["enabled", "settings"])
        XCTAssertEqual((addedAttributes["enabled"] as? NSNumber)?.boolValue, true)
        XCTAssertEqual((addedAttributes["settings"] as? [Any])?.count, 0)
        XCTAssertEqual((added["relationships"] as? [String: Any])?.keys.sorted(), ["capability"])
    }

    func testADisabledPortalCapabilityIsEnabledInPlace() throws {
        let doc = documentWith("INCREASED_MEMORY_LIMIT", enabled: false)
        let caps = capabilities(try json(PortalBundleIDs.enableBody(document: doc, capabilityID: "INCREASED_MEMORY_LIMIT", teamID: "ABCDE12345", bundle: "com.example.app")))
        XCTAssertEqual(caps.count, 4)
        let memory = try XCTUnwrap(capability(caps, "INCREASED_MEMORY_LIMIT"))
        XCTAssertEqual(memory["id"] as? String, "B1_INCREASED_MEMORY_LIMIT")
        XCTAssertEqual(((memory["attributes"] as? [String: Any])?["enabled"] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(caps.filter { PortalBundleIDs.capabilityType($0) == "INCREASED_MEMORY_LIMIT" }.count, 1)
    }

    func testCapabilityEnabledReadsTheGraph() throws {
        XCTAssertNil(try PortalBundleIDs.capabilityEnabled(document: bundleDocument(), id: "INCREASED_MEMORY_LIMIT", bundle: "b"))
        XCTAssertEqual(try PortalBundleIDs.capabilityEnabled(document: documentWith("INCREASED_MEMORY_LIMIT", enabled: false), id: "INCREASED_MEMORY_LIMIT", bundle: "b"), false)
        XCTAssertEqual(try PortalBundleIDs.capabilityEnabled(document: documentWith("INCREASED_MEMORY_LIMIT", enabled: true), id: "increased_memory_limit", bundle: "b"), true)
    }

    func testAnIncompleteListIsNeverWrittenBackWhenEnabling() throws {
        var doc = bundleDocument()
        var data = doc["data"] as! [String: Any]
        data["relationships"] = ["bundleIdCapabilities": ["data": [["type": "bundleIdCapabilities", "id": "B1_PUSH"]], "links": ["next": "https://x?cursor=2"]]]
        doc["data"] = data
        XCTAssertThrowsError(try PortalBundleIDs.enableBody(document: doc, capabilityID: "INCREASED_MEMORY_LIMIT", teamID: "T", bundle: "com.example.app")) {
            XCTAssertTrue(($0 as? XlessError)?.cause.contains("nothing was sent") ?? false, "\($0)")
        }
        XCTAssertThrowsError(try PortalBundleIDs.capabilityEnabled(document: doc, id: "INCREASED_MEMORY_LIMIT", bundle: "com.example.app"))
    }

    func testAnOddCapabilityIDIsNeverSent() {
        for id in ["X\"Y", "", "lower", String(repeating: "A", count: 65)] {
            XCTAssertThrowsError(try PortalBundleIDs.enableBody(document: bundleDocument(), capabilityID: id, teamID: "T", bundle: "com.example.app"), id) {
                XCTAssertTrue(($0 as? XlessError)?.cause.contains("refused to send a capability ID") ?? false, "\($0)")
            }
        }
    }

    // MARK: Enabling through the portal (#241)

    let memory = PortalCapabilityName(id: "INCREASED_MEMORY_LIMIT", name: "Increased Memory Limit",
                                      entitlement: "com.apple.developer.kernel.increased-memory-limit", idRecorded: true)
    let catalog: [String: Any] = ["data": [["type": "capabilities", "id": "PUSH_NOTIFICATIONS", "attributes": ["name": "Push Notifications"]],
                                           ["type": "capabilities", "id": "INCREASED_MEMORY_LIMIT", "attributes": ["name": "Increased Memory Limit"]]]]

    /// The document a PATCH body describes: its capabilities as sent, a new one included as `B1_<TYPE>`.
    static func applying(_ body: Data, to document: [String: Any]) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let caps = (((object["data"] as! [String: Any])["relationships"] as! [String: Any])["bundleIdCapabilities"] as! [String: Any])["data"] as! [[String: Any]]
        var refs: [[String: Any]] = [], included: [[String: Any]] = []
        for var cap in caps {
            let id = cap["id"] as? String ?? "B1_\(PortalBundleIDs.capabilityType(cap) ?? "")"
            cap["id"] = id
            refs.append(["type": "bundleIdCapabilities", "id": id])
            included.append(cap)
        }
        var doc = document
        var data = doc["data"] as! [String: Any]
        data["relationships"] = ["bundleIdCapabilities": ["data": refs, "meta": ["paging": ["total": 0, "limit": 50]]]]
        doc["data"] = data
        doc["included"] = included
        return doc
    }

    /// A portal serving `initial` for the bundle ID and `catalog` for `v1/capabilities`; a PATCH answers `patchStatus`
    /// and is applied when it succeeds (or when `applyOnFailure`).
    func portalEnabling(_ initial: [String: Any], catalog: (Int, [String: Any]), patchStatus: Int = 200,
                        applyOnFailure: Bool = false, applies: Bool = true) -> (PortalWebClient, MockTransport) {
        let doc = Box(initial)
        let catalogStatus = catalog.0, catalogBody = try! JSONSerialization.data(withJSONObject: catalog.1)
        return makePortal { r in
            if r.url!.lastPathComponent == "listProvisioningProfiles.action" { return .json(200, ["resultCode": 0], headers: ["csrf": "t", "csrf_ts": "1"]) }
            if r.url!.lastPathComponent == "capabilities" {
                return MockTransport.Reply(status: catalogStatus, headers: ["Content-Type": "application/json"], body: catalogBody)
            }
            if r.httpMethod == "PATCH" {
                if applies && (patchStatus < 300 || applyOnFailure) { doc.value = try Self.applying(r.httpBody!, to: doc.value) }
                if patchStatus >= 300 { return .json(patchStatus, ["errors": [["status": "\(patchStatus)", "detail": "The capability is not available for this team."]]]) }
                return .json(patchStatus, ["data": ["type": "bundleIds", "id": "B1"]])
            }
            return .json(200, doc.value)
        }
    }

    func patches(_ mock: MockTransport) -> [URLRequest] { mock.requests.filter { $0.httpMethod == "PATCH" } }

    func sentCapabilityIDs(_ patch: URLRequest) throws -> [String] {
        capabilities(try json(XCTUnwrap(patch.httpBody))).compactMap(PortalBundleIDs.capabilityType)
    }

    func testEnableSendsOnePatchAndChecksTheResult() async throws {
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, catalog))
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertEqual(change, PortalCapabilityChange(id: "INCREASED_MEMORY_LIMIT", changed: true, catalogued: true))
        let sent = patches(mock)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.url?.absoluteString, "https://developer.apple.com/services-account/v1/bundleIds/B1")
        XCTAssertEqual(sent.first?.header("csrf"), "t")
        XCTAssertEqual(try sentCapabilityIDs(XCTUnwrap(sent.first)), ["PUSH_NOTIFICATIONS", "APPLE_PAY", "APP_GROUPS", "INCREASED_MEMORY_LIMIT"])
        let lookup = try XCTUnwrap(mock.requests.first { $0.url!.lastPathComponent == "capabilities" })
        XCTAssertEqual(lookup.url?.absoluteString, "https://developer.apple.com/services-account/v1/capabilities")
        XCTAssertEqual(lookup.header("X-HTTP-Method-Override"), "GET")
        XCTAssertEqual(try json(XCTUnwrap(lookup.httpBody))["urlEncodedQueryParams"] as? String, "filter%5BbundleId%5D=B1")
    }

    func testAnEnabledCapabilitySendsNothing() async throws {
        let (portal, mock) = portalEnabling(documentWith("INCREASED_MEMORY_LIMIT", enabled: true), catalog: (200, catalog))
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertEqual(change, PortalCapabilityChange(id: "INCREASED_MEMORY_LIMIT", changed: false, catalogued: false))
        XCTAssertTrue(patches(mock).isEmpty)
        XCTAssertFalse(mock.requests.contains { $0.url!.lastPathComponent == "capabilities" })
    }

    func testADisabledCapabilityIsEnabledThroughThePortal() async throws {
        let (portal, mock) = portalEnabling(documentWith("INCREASED_MEMORY_LIMIT", enabled: false), catalog: (200, catalog))
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertEqual(change, PortalCapabilityChange(id: "INCREASED_MEMORY_LIMIT", changed: true, catalogued: true))
        XCTAssertEqual(patches(mock).count, 1)
    }

    func testTheCatalogNameDecidesTheIDWhenItDiffers() async throws {
        let renamed: [String: Any] = ["data": [["type": "capabilities", "id": "MEMORY_LIMIT_V2", "attributes": ["name": "Increased  memory-limit"]]]]
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, renamed))
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertEqual(change, PortalCapabilityChange(id: "MEMORY_LIMIT_V2", changed: true, catalogued: true))
        XCTAssertEqual(try sentCapabilityIDs(XCTUnwrap(patches(mock).first)).last, "MEMORY_LIMIT_V2")

        // The rules, in order: the ID, then the name, then the entitlement key anywhere in the attributes.
        let byKey = PortalCatalogEntry(id: "MEM", name: "Something else", texts: ["Something else", "com.apple.developer.kernel.increased-memory-limit"])
        XCTAssertEqual(PortalCapabilities.match(memory, in: [PortalCatalogEntry(id: "OTHER", name: "Other", texts: ["Other"]), byKey]), "MEM")
        XCTAssertEqual(PortalCapabilities.match(memory, in: [byKey, PortalCatalogEntry(id: "increased_memory_limit", name: nil, texts: [])]), "INCREASED_MEMORY_LIMIT")
        // Two entries with the same name and different IDs: the name rule decides nothing; the key rule does.
        let twins = [PortalCatalogEntry(id: "A1", name: "Increased Memory Limit", texts: ["Increased Memory Limit"]),
                     PortalCatalogEntry(id: "A2", name: "Increased Memory Limit", texts: ["Increased Memory Limit"])]
        XCTAssertNil(PortalCapabilities.match(memory, in: twins))
        XCTAssertEqual(PortalCapabilities.match(memory, in: twins + [byKey]), "MEM")
        // The parser reads nested attribute strings, drops other types and odd IDs, and sees a next page.
        let parsed = try XCTUnwrap(PortalCapabilities.parse(try JSONSerialization.data(withJSONObject: [
            "data": [["type": "capabilities", "id": "MEM", "attributes": ["name": "X", "entitlements": [["key": "com.apple.developer.kernel.increased-memory-limit"]]]],
                     ["type": "bundleIds", "id": "B1"], ["type": "capabilities", "id": "bad id\""]],
            "links": ["next": "https://x?cursor=2"]])))
        XCTAssertEqual(parsed.entries.map(\.id), ["MEM"])
        XCTAssertTrue(parsed.entries[0].texts.contains("com.apple.developer.kernel.increased-memory-limit"))
        XCTAssertFalse(parsed.complete)
        XCTAssertNil(PortalCapabilities.parse(Data("{}".utf8)))
    }

    func testACatalogWithoutTheCapabilityStopsBeforeThePatch() async throws {
        let pushOnly: [String: Any] = ["data": [["type": "capabilities", "id": "PUSH_NOTIFICATIONS", "attributes": ["name": "Push Notifications"]]]]
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, pushOnly))
        do { _ = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError {
            XCTAssertTrue(e.cause.contains("does not offer Increased Memory Limit (INCREASED_MEMORY_LIMIT) for com.example.app; nothing was sent"), e.cause)
            XCTAssertTrue(e.fix.contains("need Apple's approval"), e.fix)
        }
        XCTAssertTrue(patches(mock).isEmpty)
    }

    func testAnUnreadableCatalogFallsBackToTheRecordedID() async throws {
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (404, ["errors": [["status": "404"]]]))
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertEqual(change, PortalCapabilityChange(id: "INCREASED_MEMORY_LIMIT", changed: true, catalogued: false))
        XCTAssertEqual(try sentCapabilityIDs(XCTUnwrap(patches(mock).first)).last, "INCREASED_MEMORY_LIMIT")

        // A malformed answer, or a list with more pages and no match: the same.
        let (malformed, _) = portalEnabling(bundleDocument(), catalog: (200, ["nothing": true]))
        let fromMalformed = try await PortalBundleIDs(portal: malformed).enable(memory, on: bundle)
        XCTAssertFalse(fromMalformed.catalogued)

        // An empty list, or one whose entries xless cannot read: unreadable too, not "the portal does not offer it".
        for unusable: [String: Any] in [["data": []], ["data": [["type": "somethingElse", "id": "INCREASED_MEMORY_LIMIT"]]]] {
            let (empty, emptyMock) = portalEnabling(bundleDocument(), catalog: (200, unusable))
            let fromEmpty = try await PortalBundleIDs(portal: empty).enable(memory, on: bundle)
            XCTAssertEqual(fromEmpty, PortalCapabilityChange(id: "INCREASED_MEMORY_LIMIT", changed: true, catalogued: false))
            XCTAssertEqual(try sentCapabilityIDs(XCTUnwrap(patches(emptyMock).first)).last, "INCREASED_MEMORY_LIMIT")
        }

        let weather = PortalCapabilityName(id: "WEATHERKIT", name: "WeatherKit", entitlement: "com.apple.developer.weatherkit", idRecorded: false)
        let (guessed, guessedMock) = portalEnabling(bundleDocument(), catalog: (404, [:]))
        do { _ = try await PortalBundleIDs(portal: guessed).enable(weather, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("could not read the developer portal's capabilities to find the ID of WeatherKit; nothing was sent"), e.cause) }
        XCTAssertTrue(patches(guessedMock).isEmpty)

        let (forbidden, forbiddenMock) = portalEnabling(bundleDocument(), catalog: (403, ["errors": [["status": "403", "detail": "Forbidden"]]]))
        do { _ = try await PortalBundleIDs(portal: forbidden).enable(memory, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("HTTP 403"), e.cause) }
        XCTAssertTrue(patches(forbiddenMock).isEmpty)
    }

    func testARefusedEnableIsApplesAnswer() async throws {
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, catalog), patchStatus: 409)
        do { _ = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError {
            XCTAssertTrue(e.cause.contains("HTTP 409 to PATCH /services-account/v1/bundleIds/B1"), e.cause)
            XCTAssertTrue(e.cause.contains("The capability is not available for this team."), e.cause)
        }
        XCTAssertEqual(patches(mock).count, 1)
    }

    func testAServerErrorOnEnableIsSettledByReadingAgain() async throws {
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, catalog), patchStatus: 502, applyOnFailure: true)
        let change = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle)
        XCTAssertTrue(change.changed)
        XCTAssertEqual(patches(mock).count, 1)

        let (unchanged, unchangedMock) = portalEnabling(bundleDocument(), catalog: (200, catalog), patchStatus: 503)
        do { _ = try await PortalBundleIDs(portal: unchanged).enable(memory, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("HTTP 503"), e.cause) }
        XCTAssertEqual(patches(unchangedMock).count, 1)
    }

    func testAPatchThatDidNotEnableIsAnError() async throws {
        let (portal, mock) = portalEnabling(bundleDocument(), catalog: (200, catalog), applies: false)
        do { _ = try await PortalBundleIDs(portal: portal).enable(memory, on: bundle); XCTFail("expected an error") }
        catch let e as XlessError { XCTAssertTrue(e.cause.contains("accepted the change to com.example.app, but Increased Memory Limit is not enabled on it"), e.cause) }
        XCTAssertEqual(patches(mock).count, 1)
    }
}
