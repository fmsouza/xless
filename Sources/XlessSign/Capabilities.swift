import Foundation
import XlessASC
import XlessCore

/// A capability to enable on a bundle ID, with the settings the entitlements imply.
public struct CapabilityRequest: Sendable, Equatable {
    public var type: CapabilityType
    public var settings: [CapabilitySetting]
    public init(_ type: CapabilityType, settings: [CapabilitySetting] = []) { self.type = type; self.settings = settings }
}

/// What a bundle's entitlements need: the capabilities xless enables, and the gated keys it cannot enable.
public struct CapabilityNeeds: Sendable, Equatable {
    public var requests: [CapabilityRequest]
    public var unmapped: [String]
    /// The capability types, as the API spells them.
    public var types: [String] { requests.map(\.type.rawValue) }
}

/// A capability the App Store Connect API has no type for: enabled in the developer portal, or through the Apple ID web
/// session (`xless bundle-ids capabilities <bundle-id> enable <id>`).
public struct PortalOnlyCapability: Sendable, Equatable {
    /// The entitlement key it grants.
    public let key: String
    /// The developer portal's name for it.
    public let name: String
    /// The portal's capability ID; also the name on xless's command line.
    public let id: String
    /// The ID is recorded by an open-source client (fastlane's Spaceship); false: xless's guess, resolved by name only.
    public let idRecorded: Bool

    public init(key: String, name: String, id: String, idRecorded: Bool) {
        self.key = key; self.name = name; self.id = id; self.idRecorded = idRecorded
    }
}

/// Bundle-ID capabilities that the app's entitlements require; a profile only carries an entitlement once the matching
/// capability is enabled on the identifier.
public enum Capabilities {
    /// Gated entitlement key → the capability type that grants it, on the platforms where Apple spells the key that way.
    /// Every type is a value of the API's `CapabilityType` (Apple's OpenAPI spec 4.6.1; `CapabilityType` in XlessASC);
    /// the two types with no entitlement (In-App Purchase, Maps on iOS) are enabled with `xless bundle-ids capabilities`
    /// only. Keys with no type (App Attest, Declared Age Range, the increased memory limit, …) are portal-only (`portalOnly`):
    /// they are enabled through the Apple ID web session or by hand in the developer portal, and reach the profile through
    /// the refresh in `SignStage` (ruling R13).
    /// App groups, iCloud containers and merchant IDs: the API enables the capability but cannot assign the identifier.
    static let entries: [(key: String, type: CapabilityType, platforms: Set<Platform>)] = [
        ("aps-environment", .pushNotifications, [.ios]),
        ("com.apple.developer.aps-environment", .pushNotifications, [.macos]),
        ("com.apple.developer.icloud-container-identifiers", .icloud, [.ios, .macos]),
        ("com.apple.developer.icloud-container-development-container-identifiers", .icloud, [.ios, .macos]),
        ("com.apple.developer.icloud-container-environment", .icloud, [.ios, .macos]),
        ("com.apple.developer.icloud-services", .icloud, [.ios, .macos]),
        ("com.apple.developer.ubiquity-container-identifiers", .icloud, [.ios, .macos]),
        ("com.apple.developer.ubiquity-kvstore-identifier", .icloud, [.ios, .macos]),
        ("com.apple.developer.game-center", .gameCenter, [.ios, .macos]),
        ("com.apple.developer.pass-type-identifiers", .wallet, [.ios, .macos]),
        ("inter-app-audio", .interAppAudio, [.ios]),
        ("com.apple.developer.maps", .maps, [.macos]),
        ("com.apple.developer.associated-domains", .associatedDomains, [.ios, .macos]),
        ("com.apple.developer.networking.vpn.api", .personalVPN, [.ios, .macos]),
        ("com.apple.security.application-groups", .appGroups, [.ios, .macos]),
        ("com.apple.developer.healthkit", .healthKit, [.ios]),
        ("com.apple.developer.healthkit.access", .healthKit, [.ios]),
        ("com.apple.developer.healthkit.background-delivery", .healthKit, [.ios]),
        ("com.apple.developer.homekit", .homeKit, [.ios, .macos]),
        ("com.apple.external-accessory.wireless-configuration", .wirelessAccessoryConfiguration, [.ios]),
        ("com.apple.developer.in-app-payments", .applePay, [.ios, .macos]),
        ("com.apple.developer.default-data-protection", .dataProtection, [.ios]),
        ("com.apple.developer.siri", .siriKit, [.ios, .macos]),
        ("com.apple.developer.networking.networkextension", .networkExtensions, [.ios, .macos]),
        ("com.apple.developer.networking.multipath", .multipath, [.ios]),
        ("com.apple.developer.networking.HotspotConfiguration", .hotSpot, [.ios]),
        ("com.apple.developer.nfc.readersession.formats", .nfcTagReading, [.ios]),
        ("com.apple.developer.ClassKit-environment", .classKit, [.ios]),
        ("com.apple.developer.authentication-services.autofill-credential-provider", .autofillCredentialProvider, [.ios, .macos]),
        ("com.apple.developer.networking.wifi-info", .accessWiFiInformation, [.ios]),
        ("com.apple.developer.networking.custom-protocol", .networkCustomProtocol, [.ios]),
        ("com.apple.developer.coremedia.hls.low-latency", .coreMediaHLSLowLatency, [.ios, .macos]),
        ("com.apple.developer.system-extension.install", .systemExtensionInstall, [.macos]),
        ("com.apple.developer.user-management", .userManagement, [.ios]),
        ("com.apple.developer.applesignin", .appleIDAuth, [.ios, .macos]),
    ]

    /// The entitlement keys xless enables a capability for on `platform`.
    public static func map(for platform: Platform) -> [String: CapabilityType] {
        Dictionary(uniqueKeysWithValues: entries.filter { $0.platforms.contains(platform) }.map { ($0.key, $0.type) })
    }

    /// Portal-only capabilities: gated keys the App Store Connect API has no capability type for. Their IDs are the
    /// developer portal's capability IDs as fastlane records them (`spaceship/lib/spaceship/connect_api/models/
    /// bundle_id_capability.rb`, `BundleIdCapability::Type`, as of 2026-12), except WeatherKit's, which is xless's guess
    /// (`idRecorded: false`). At run time the portal's own catalog decides the ID (`PortalCapabilities` in XlessAppleID);
    /// none was checked on a real account yet (#241).
    public static let portalOnly: [PortalOnlyCapability] = [
        .init(key: "com.apple.developer.devicecheck.appattest-environment", name: "App Attest", id: "APP_ATTEST", idRecorded: true),
        .init(key: "com.apple.developer.declared-age-range", name: "Declared Age Range", id: "DECLARED_AGE_RANGE", idRecorded: true),
        .init(key: "com.apple.developer.kernel.increased-memory-limit", name: "Increased Memory Limit", id: "INCREASED_MEMORY_LIMIT", idRecorded: true),
        .init(key: "com.apple.developer.kernel.extended-virtual-addressing", name: "Extended Virtual Address Space", id: "EXTENDED_VIRTUAL_ADDRESSING", idRecorded: true),
        .init(key: "com.apple.developer.family-controls", name: "Family Controls", id: "FAMILY_CONTROLS", idRecorded: true),
        .init(key: "com.apple.developer.usernotifications.time-sensitive", name: "Time Sensitive Notifications", id: "USERNOTIFICATIONS_TIMESENSITIVE", idRecorded: true),
        .init(key: "com.apple.developer.usernotifications.communication", name: "Communication Notifications", id: "USERNOTIFICATIONS_COMMUNICATION", idRecorded: true),
        .init(key: "com.apple.developer.usernotifications.critical-alerts", name: "Critical Alerts", id: "CRITICAL_ALERTS", idRecorded: true),
        .init(key: "com.apple.developer.group-session", name: "Group Activities", id: "GROUP_ACTIVITIES", idRecorded: true),
        .init(key: "com.apple.developer.weatherkit", name: "WeatherKit", id: "WEATHERKIT", idRecorded: false),
        .init(key: "com.apple.developer.healthkit.recalibrate-estimates", name: "HealthKit Estimate Recalibration", id: "HEALTHKIT_RECALIBRATE_ESTIMATES", idRecorded: true),
        .init(key: "com.apple.developer.fileprovider.testing-mode", name: "FileProvider TestingMode", id: "FILEPROVIDER_TESTINGMODE", idRecorded: true),
        .init(key: "com.apple.developer.associated-domains.mdm-managed", name: "Associated Domains (MDM managed)", id: "MDM_MANAGED_ASSOCIATED_DOMAINS", idRecorded: true),
    ]

    /// The portal-only capability that grants entitlement `key`.
    public static func portalOnly(key: String) -> PortalOnlyCapability? { portalOnly.first { $0.key == key } }

    /// The portal-only capability a command-line argument names: its ID in any case, `-` for `_` (`increased-memory-limit`).
    public static func portalOnly(argument: String) -> PortalOnlyCapability? {
        let id = argument.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: "-", with: "_")
        return portalOnly.first { $0.id == id }
    }

    /// The portal-only IDs, in table order, for help and refusals.
    public static var portalOnlyList: String { portalOnly.map(\.id).joined(separator: ", ") }

    /// The portal-only capabilities of `user`'s gated keys that `profile` does not grant, in key order, each once.
    public static func portalOnlyMissing(user: [String: Any], profile: [String: Any]) -> [PortalOnlyCapability] {
        var out: [PortalOnlyCapability] = []
        for key in user.keys.sorted() where !isUngated(key) && profile[key] == nil {
            if let c = portalOnly(key: key), !out.contains(c) { out.append(c) }
        }
        return out
    }

    /// Keys that need no capability: the ones xless sets itself and the macOS sandbox / hardened-runtime keys.
    public static func isUngated(_ key: String) -> Bool { Entitlements.managedKeys.contains(key) || Entitlements.isUngated(key) }

    /// Data Protection's level from the entitlement's value (`NSFileProtectionComplete…`).
    static let protectionLevels = [
        "NSFileProtectionComplete": "COMPLETE_PROTECTION",
        "NSFileProtectionCompleteUnlessOpen": "PROTECTED_UNLESS_OPEN",
        "NSFileProtectionCompleteUntilFirstUserAuthentication": "PROTECTED_UNTIL_FIRST_USER_AUTH",
    ]

    /// The settings `type` is enabled with for these entitlements: the Data Protection level they name (Complete when
    /// they name none xless knows), CloudKit for iCloud, primary-app consent for Sign in with Apple.
    static func settings(for type: CapabilityType, entitlements: [String: Any]) -> [CapabilitySetting] {
        if type == .dataProtection, let value = entitlements["com.apple.developer.default-data-protection"] as? String,
           let level = protectionLevels[value] {
            return [CapabilitySetting(.dataProtectionPermissionLevel, level)]
        }
        return CapabilitySetting.defaults(for: type)
    }

    /// The capabilities for the mapped gated keys (each once, in key order), and the gated keys xless cannot enable
    /// itself. Unmapped keys are not refused here: they may have been enabled manually in the portal, which
    /// `Entitlements.merge` checks against the profile.
    public static func required(entitlements: [String: Any], platform: Platform,
                                map: [String: CapabilityType]? = nil) -> CapabilityNeeds {
        let map = map ?? Self.map(for: platform)
        var needs = CapabilityNeeds(requests: [], unmapped: [])
        for key in entitlements.keys.sorted() where !isUngated(key) {
            guard let type = map[key] else { needs.unmapped.append(key); continue }
            if !needs.requests.contains(where: { $0.type == type }) {
                needs.requests.append(CapabilityRequest(type, settings: settings(for: type, entitlements: entitlements)))
            }
        }
        return needs
    }

    /// The requests whose capability is not enabled, whatever the settings of the ones that are.
    public static func missing(_ requests: [CapabilityRequest], in existing: [SigningCapability]) -> [CapabilityRequest] {
        requests.filter { r in !existing.contains { $0.type == r.type.rawValue } }
    }
}
