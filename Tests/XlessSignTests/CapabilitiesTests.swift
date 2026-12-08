import Testing
import Foundation
@testable import XlessSign
@testable import XlessASC
@testable import XlessCore

private let testMap: [String: CapabilityType] = ["com.apple.developer.associated-domains": .associatedDomains]

@Test func mappedKeyNeedsItsCapability() {
    let r = Capabilities.required(entitlements: ["com.apple.developer.associated-domains": ["applinks:example.com"]], platform: .ios, map: testMap)
    #expect(r.types == ["ASSOCIATED_DOMAINS"])
    #expect(r.unmapped.isEmpty)
}

@Test func memoryLimitKeyIsPortalOnlyAndUnmapped() {
    let key = "com.apple.developer.kernel.increased-memory-limit"
    #expect(Capabilities.map(for: .ios)[key] == nil && Capabilities.map(for: .macos)[key] == nil)
    let r = Capabilities.required(entitlements: [key: true], platform: .ios)
    #expect(r.types.isEmpty)
    #expect(r.unmapped == [key])
}

@Test func managedAndUngatedKeysNeedNoCapability() {
    let ents: [String: Any] = ["get-task-allow": false, "application-identifier": "x", "com.apple.security.app-sandbox": true,
                               "com.apple.security.network.client": true]
    let r = Capabilities.required(entitlements: ents, platform: .macos)
    #expect(r.types.isEmpty && r.unmapped.isEmpty)
}

@Test func unknownGatedKeyIsReportedNotRefused() {
    let r = Capabilities.required(entitlements: ["com.apple.developer.foo": true], platform: .ios)
    #expect(r.types.isEmpty)
    #expect(r.unmapped == ["com.apple.developer.foo"])
}

private func account(_ t: MockTransport) -> APISigningAccount {
    APISigningAccount(resources: ASCResources(client: ASCClient(credentials: testCreds, transport: t, sleep: { _ in })), stage: .sign)
}

@Test func enableMissingEnablesMissingCapability() async throws {
    let t = MockTransport([(200, #"{"data":[{"type":"bundleIdCapabilities","id":"X","attributes":{"capabilityType":"PUSH_NOTIFICATIONS"}}]}"#),
                           (201, #"{"data":{"type":"bundleIdCapabilities","id":"N","attributes":{"capabilityType":"ASSOCIATED_DOMAINS"}}}"#)])
    let changed = try await account(t).enableMissing([CapabilityRequest(.associatedDomains)], on: "B1", identifier: "a.b")
    #expect(changed)
    #expect(t.requests.count == 2)
    #expect(t.requests[0].url!.path == "/v1/bundleIds/B1/bundleIdCapabilities")
    #expect(URLComponents(url: t.requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "limit" } != true)
    #expect(t.requests[1].httpMethod == "POST")
    #expect(t.requests[1].url!.path == "/v1/bundleIdCapabilities")
    let json = try JSONSerialization.jsonObject(with: t.requests[1].httpBody!) as! NSDictionary
    let expected: NSDictionary = ["data": ["type": "bundleIdCapabilities",
                                           "attributes": ["capabilityType": "ASSOCIATED_DOMAINS"],
                                           "relationships": ["bundleId": ["data": ["type": "bundleIds", "id": "B1"]]]]]
    #expect(json == expected)
}

@Test func enableMissingLeavesPresentCapabilityAlone() async throws {
    let t = MockTransport([(200, #"{"data":[{"type":"bundleIdCapabilities","id":"X","attributes":{"capabilityType":"ASSOCIATED_DOMAINS"}}]}"#)])
    let changed = try await account(t).enableMissing([CapabilityRequest(.associatedDomains)], on: "B1", identifier: "a.b")
    #expect(!changed)
    #expect(t.requests.count == 1)
}

@Test func enableMissingWithNothingRequiredMakesNoRequests() async throws {
    let t = MockTransport([])
    #expect(try await account(t).enableMissing([], on: "B1", identifier: "a.b") == false)
    #expect(t.requests.isEmpty)
}

// MARK: Every capability type with an entitlement

@Test func everyCapabilityTypeWithAnEntitlementIsMapped() {
    let mapped = Set(Capabilities.map(for: .ios).values).union(Capabilities.map(for: .macos).values)
    // In-App Purchase has no entitlement; everything else is reachable from some key.
    #expect(Set(CapabilityType.allCases).subtracting(mapped) == [.inAppPurchase])
    // No portal-only key is also mapped.
    for key in Capabilities.portalOnly.map(\.key) {
        #expect(Capabilities.map(for: .ios)[key] == nil && Capabilities.map(for: .macos)[key] == nil, "\(key)")
    }
}

@Test func iosAndMacOSKeySpellings() {
    let ios = Capabilities.map(for: .ios), mac = Capabilities.map(for: .macos)
    #expect(ios["aps-environment"] == .pushNotifications && mac["aps-environment"] == nil)
    #expect(mac["com.apple.developer.aps-environment"] == .pushNotifications && ios["com.apple.developer.aps-environment"] == nil)
    for key in ["com.apple.developer.icloud-container-identifiers", "com.apple.developer.icloud-services",
                "com.apple.developer.ubiquity-kvstore-identifier", "com.apple.developer.ubiquity-container-identifiers"] {
        #expect(ios[key] == .icloud && mac[key] == .icloud, "\(key)")
    }
    #expect(ios["com.apple.developer.applesignin"] == .appleIDAuth && mac["com.apple.developer.applesignin"] == .appleIDAuth)
    #expect(ios["com.apple.developer.in-app-payments"] == .applePay && mac["com.apple.developer.in-app-payments"] == .applePay)
    #expect(ios["com.apple.developer.default-data-protection"] == .dataProtection)
    #expect(ios["com.apple.developer.nfc.readersession.formats"] == .nfcTagReading && mac["com.apple.developer.nfc.readersession.formats"] == nil)
    #expect(ios["com.apple.developer.healthkit"] == .healthKit && ios["com.apple.developer.healthkit.access"] == .healthKit)
    #expect(mac["com.apple.developer.system-extension.install"] == .systemExtensionInstall && ios["com.apple.developer.system-extension.install"] == nil)
    #expect(mac["com.apple.developer.maps"] == .maps)
    #expect(ios["com.apple.security.application-groups"] == .appGroups && mac["com.apple.security.application-groups"] == .appGroups)
}

@Test func iCloudKeysNeedOneCapabilityWithCloudKit() {
    let ents: [String: Any] = ["com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.app"],
                               "com.apple.developer.icloud-services": ["CloudKit"],
                               "com.apple.developer.ubiquity-kvstore-identifier": "$(TeamIdentifierPrefix)com.example.app"]
    for platform in Platform.allCases {
        let r = Capabilities.required(entitlements: ents, platform: platform)
        #expect(r.requests == [CapabilityRequest(.icloud, settings: [CapabilitySetting(.icloudVersion, "XCODE_6")])], "\(platform)")
        #expect(r.unmapped.isEmpty)
    }
}

@Test func signInWithAppleIsThePrimaryApp() {
    let r = Capabilities.required(entitlements: ["com.apple.developer.applesignin": ["Default"]], platform: .ios)
    #expect(r.requests == [CapabilityRequest(.appleIDAuth, settings: [CapabilitySetting(.appleIDAuthAppConsent, "PRIMARY_APP_CONSENT")])])
}

@Test func dataProtectionTakesItsLevelFromTheEntitlement() {
    func level(_ value: Any) -> [CapabilitySetting] {
        Capabilities.required(entitlements: ["com.apple.developer.default-data-protection": value], platform: .ios).requests.first?.settings ?? []
    }
    #expect(level("NSFileProtectionComplete") == [CapabilitySetting(.dataProtectionPermissionLevel, "COMPLETE_PROTECTION")])
    #expect(level("NSFileProtectionCompleteUnlessOpen") == [CapabilitySetting(.dataProtectionPermissionLevel, "PROTECTED_UNLESS_OPEN")])
    #expect(level("NSFileProtectionCompleteUntilFirstUserAuthentication") == [CapabilitySetting(.dataProtectionPermissionLevel, "PROTECTED_UNTIL_FIRST_USER_AUTH")])
    #expect(level("NSFileProtectionNone") == [CapabilitySetting(.dataProtectionPermissionLevel, "COMPLETE_PROTECTION")])
    #expect(level(true) == [CapabilitySetting(.dataProtectionPermissionLevel, "COMPLETE_PROTECTION")])
}

@Test func capabilitiesWithoutSettingsSendNone() {
    let r = Capabilities.required(entitlements: ["com.apple.developer.game-center": true, "com.apple.developer.siri": true], platform: .macos)
    #expect(r.requests == [CapabilityRequest(.gameCenter), CapabilityRequest(.siriKit)])
}

@Test func enableMissingSendsTheSettings() async throws {
    let t = MockTransport([(200, #"{"data":[]}"#),
                           (201, #"{"data":{"type":"bundleIdCapabilities","id":"N","attributes":{"capabilityType":"ICLOUD"}}}"#)])
    let changed = try await account(t).enableMissing([CapabilityRequest(.icloud, settings: [CapabilitySetting(.icloudVersion, "XCODE_6")])],
                                                on: "B1", identifier: "a.b")
    #expect(changed)
    let json = try JSONSerialization.jsonObject(with: t.requests[1].httpBody!) as! NSDictionary
    let expected: NSDictionary = ["data": ["type": "bundleIdCapabilities",
                                           "attributes": ["capabilityType": "ICLOUD",
                                                          "settings": [["key": "ICLOUD_VERSION", "options": [["key": "XCODE_6", "enabled": true]]]]],
                                           "relationships": ["bundleId": ["data": ["type": "bundleIds", "id": "B1"]]]]]
    #expect(json == expected)
}

@Test func aMappedKeyStillMissingPointsToTheCommand() {
    let e = Entitlements.refusal(.missing(key: "com.apple.developer.icloud-container-identifiers"), platform: .ios, teamID: "T", bundleID: "a.b")
    #expect(e.cause == "entitlement 'com.apple.developer.icloud-container-identifiers' is not granted by the provisioning profile for a.b")
    #expect(e.fix.hasPrefix("check that iCloud is enabled with `xless bundle-ids capabilities a.b list` (enable it with `xless bundle-ids capabilities a.b enable ICLOUD`). iCloud also needs an iCloud container assigned to a.b"))
    #expect(e.fix.hasSuffix(Entitlements.finishFirst))
    let siwa = Entitlements.refusal(.missing(key: "com.apple.developer.applesignin"), platform: .macos, teamID: "T", bundleID: "a.b")
    #expect(siwa.fix == "check that Sign in with Apple is enabled with `xless bundle-ids capabilities a.b list` (enable it with `xless bundle-ids capabilities a.b enable APPLE_ID_AUTH`). Then re-run. \(Entitlements.finishFirst)")
}

// MARK: Portal-only capabilities

@Test func portalOnlyCapabilitiesHaveOneKeyAndOneIDEach() {
    let all = Capabilities.portalOnly
    #expect(all.count == 13)
    #expect(Set(all.map(\.key)).count == all.count && Set(all.map(\.id)).count == all.count)
    for c in all {
        #expect(c.id.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }, "\(c.id)")
        #expect(Capabilities.map(for: .ios)[c.key] == nil && Capabilities.map(for: .macos)[c.key] == nil, "\(c.key)")
    }
    #expect(Capabilities.portalOnly(key: "com.apple.developer.kernel.increased-memory-limit")
            == PortalOnlyCapability(key: "com.apple.developer.kernel.increased-memory-limit", name: "Increased Memory Limit", id: "INCREASED_MEMORY_LIMIT", idRecorded: true))
    #expect(Capabilities.portalOnly(key: "com.apple.developer.weatherkit")?.idRecorded == false)
    #expect(Capabilities.portalOnly(key: "com.example.unknown") == nil)
}

@Test func aPortalOnlyCapabilityIsNamedByItsIDInAnyCase() {
    #expect(Capabilities.portalOnly(argument: "increased-memory-limit")?.id == "INCREASED_MEMORY_LIMIT")
    #expect(Capabilities.portalOnly(argument: "App_Attest")?.id == "APP_ATTEST")
    #expect(Capabilities.portalOnly(argument: "ICLOUD") == nil && Capabilities.portalOnly(argument: "com.apple.developer.kernel.increased-memory-limit") == nil)
    #expect(Capabilities.portalOnlyList.hasPrefix("APP_ATTEST, DECLARED_AGE_RANGE, INCREASED_MEMORY_LIMIT"))
}

@Test func portalOnlyMissingListsWhatTheProfileLacks() {
    let mem = "com.apple.developer.kernel.increased-memory-limit", attest = "com.apple.developer.devicecheck.appattest-environment"
    let user: [String: Any] = [mem: true, attest: "production", "aps-environment": "production", "com.example.unknown": true]
    #expect(Capabilities.portalOnlyMissing(user: user, profile: [attest: "production"]).map(\.id) == ["INCREASED_MEMORY_LIMIT"])
    #expect(Capabilities.portalOnlyMissing(user: user, profile: [mem: true, attest: "production"]).isEmpty)
    #expect(Capabilities.portalOnlyMissing(user: user, profile: [:]).map(\.id) == ["APP_ATTEST", "INCREASED_MEMORY_LIMIT"])
}

@Test func aPortalOnlyKeyStillMissingNamesTheCommand() {
    let e = Entitlements.refusal(.missing(key: "com.apple.developer.kernel.increased-memory-limit"), platform: .ios, teamID: "T", bundleID: "a.b")
    #expect(e.cause == "entitlement 'com.apple.developer.kernel.increased-memory-limit' is not granted by the provisioning profile for a.b; its capability (Increased Memory Limit) is portal-only: the App Store Connect API cannot enable it")
    #expect(e.fix == "enable it with `xless bundle-ids capabilities a.b enable INCREASED_MEMORY_LIMIT` (Apple ID web session) or at developer.apple.com/account/resources/identifiers, then re-run; after `xless auth login --keep`, `sign` enables it by itself. \(Entitlements.finishFirst)")
}

@Test func anUnknownGatedKeyKeepsTheManualRefusal() {
    let e = Entitlements.refusal(.missing(key: "com.example.unknown"), platform: .ios, teamID: "T", bundleID: "a.b")
    #expect(e.cause == "entitlement 'com.example.unknown' is not granted by the provisioning profile for a.b; xless cannot enable this capability automatically")
    #expect(e.fix == "enable the matching capability for a.b at developer.apple.com/account/resources/identifiers, then re-run. \(Entitlements.finishFirst)")
}
