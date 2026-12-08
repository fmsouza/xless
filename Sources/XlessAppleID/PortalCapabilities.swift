import Foundation
import XlessCore

// Portal-only capabilities (#241): the ones App Store Connect's API has no capability type for (Increased Memory Limit,
// App Attest, …). The developer portal lists the capabilities a bundle ID may have with `GET v1/capabilities` filtered
// by the bundle ID, and enables one with the bundle ID's PATCH (`PortalBundleIDs.enable`). Sources: fastlane
// `spaceship/lib/spaceship/connect_api/provisioning/provisioning.rb` (`get_available_bundle_id_capabilities`,
// `patch_bundle_id_capability`) and `spaceship/lib/spaceship/connect_api/models/bundle_id_capability.rb` (the IDs). The
// response's shape beyond `data[].id` / `attributes.name` is not recorded; not checked on a real account yet (#241).

/// What xless knows of one portal-only capability (the `xless` target builds it from XlessSign's `PortalOnlyCapability`).
public struct PortalCapabilityName: Sendable, Equatable {
    /// The portal's capability ID as xless records it (`INCREASED_MEMORY_LIMIT`).
    public var id: String
    /// The portal's name for it (`Increased Memory Limit`).
    public var name: String
    /// The entitlement key it grants.
    public var entitlement: String
    /// The ID is recorded by an open-source client; false: a guess, never sent without the portal's catalog naming it.
    public var idRecorded: Bool

    public init(id: String, name: String, entitlement: String, idRecorded: Bool) {
        self.id = id; self.name = name; self.entitlement = entitlement; self.idRecorded = idRecorded
    }
}

/// What enabling a portal-only capability did.
public struct PortalCapabilityChange: Sendable, Equatable {
    /// The ID sent, or found enabled.
    public var id: String
    /// False: it was enabled already and nothing was sent.
    public var changed: Bool
    /// The ID came from the portal's catalog (false: xless's recorded ID, or nothing was looked up).
    public var catalogued: Bool

    public init(id: String, changed: Bool, catalogued: Bool) {
        self.id = id; self.changed = changed; self.catalogued = catalogued
    }
}

/// One capability of the portal's catalog: its ID, its name, and every string in its attributes (nested ones too).
public struct PortalCatalogEntry: Sendable, Equatable {
    public var id: String
    public var name: String?
    public var texts: [String]

    public init(id: String, name: String?, texts: [String]) {
        self.id = id; self.name = name; self.texts = texts
    }
}

/// The developer portal's catalog of capabilities (`v1/capabilities`), read to find a portal-only capability's ID.
public struct PortalCapabilities: Sendable {
    static let path = "v1/capabilities"
    public let portal: PortalWebClient

    public init(portal: PortalWebClient) { self.portal = portal }

    /// The capabilities the portal offers `bundle` (`filter[bundleId]`, fastlane's form); `complete` is false when the
    /// answer has a next page.
    public func catalog(for bundle: PortalBundleID) async throws -> (entries: [PortalCatalogEntry], complete: Bool) {
        let data = try await portal.jsonAPI("GET", Self.path, query: [("filter[bundleId]", bundle.id)], page: PortalBundleIDs.page)
        guard let parsed = Self.parse(data) else {
            throw AppleWebFailure.malformed(.developerPortal, method: "GET", path: "/services-account/\(Self.path)", what: "no list of capabilities",
                                            page: PortalBundleIDs.page)
        }
        return parsed
    }

    /// The catalog in an answer; nil when it has no `data` array. Entries of another type, or with an ID that is not
    /// letters, digits and `_`, are dropped; IDs are upper-cased.
    static func parse(_ data: Data) -> (entries: [PortalCatalogEntry], complete: Bool)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = object["data"] as? [[String: Any]] else { return nil }
        let entries = list.compactMap { resource -> PortalCatalogEntry? in
            guard resource["type"] as? String == "capabilities", let id = resource["id"] as? String,
                  PortalBundleIDs.isCapabilityID(id.uppercased()) else { return nil }
            let attributes = resource["attributes"] as? [String: Any] ?? [:]
            return PortalCatalogEntry(id: id.uppercased(), name: attributes["name"] as? String, texts: strings(attributes))
        }
        let next = (object["links"] as? [String: Any])?["next"] as? String
        return (entries, next?.isEmpty ?? true)
    }

    /// Every string in a JSON value, nested ones too, in key order.
    static func strings(_ value: Any) -> [String] {
        if let s = value as? String { return [s] }
        if let a = value as? [Any] { return a.flatMap(strings) }
        if let d = value as? [String: Any] { return d.keys.sorted().flatMap { strings(d[$0]!) } }
        return []
    }

    /// A name reduced to its lower-cased letters and digits (`Increased  memory-limit` → `increasedmemorylimit`).
    static func folded(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// The catalog's ID for `c`, by these rules in order: the same ID (in any case), the same name (letters and digits,
    /// any case), an attribute holding the entitlement key. A rule that finds several different IDs decides nothing.
    public static func match(_ c: PortalCapabilityName, in entries: [PortalCatalogEntry]) -> String? {
        let name = folded(c.name)
        let rules: [(PortalCatalogEntry) -> Bool] = [
            { $0.id.uppercased() == c.id.uppercased() },
            { !name.isEmpty && $0.name.map(folded) == name },
            { $0.texts.contains(c.entitlement) },
        ]
        for rule in rules {
            let ids = entries.filter(rule).map { $0.id.uppercased() }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            if ids.count == 1 { return ids[0] }
        }
        return nil
    }

    /// The ID to send for `c` on `bundle`: the catalog's when it names one. A complete catalog without it is an error
    /// (the team or the platform does not offer it); a catalog that cannot be read falls back to xless's recorded ID,
    /// never to a guess. A refused session (401/403) is an error.
    public func resolve(_ c: PortalCapabilityName, for bundle: PortalBundleID) async throws -> (id: String, catalogued: Bool) {
        let response = try await portal.jsonAPIResponse("GET", Self.path, query: [("filter[bundleId]", bundle.id)])
        if response.status == 401 || response.status == 403 {
            throw AppleWebFailure.refused(.developerPortal, method: "GET", path: "/services-account/\(Self.path)", response: response, page: PortalBundleIDs.page)
        }
        if response.isSuccess, let parsed = Self.parse(response.data) {
            if let id = Self.match(c, in: parsed.entries) { return (id, true) }
            if parsed.complete {
                throw XlessError(.account, "the developer portal does not offer \(c.name) (\(c.id)) for \(bundle.identifier); nothing was sent",
                                 fix: "check at \(PortalBundleIDs.page) that the team may use it (some capabilities need Apple's approval first, some exist on one platform only); re-run with --verbose to see the portal's list")
            }
        }
        guard c.idRecorded else {
            throw XlessError(.account, "xless could not read the developer portal's capabilities to find the ID of \(c.name); nothing was sent",
                             fix: "enable it at \(PortalBundleIDs.page) (\(bundle.identifier) → \(c.name)); re-run with --verbose to see the exchange")
        }
        return (c.id.uppercased(), false)
    }
}

extension PortalBundleIDs {
    /// Enables portal-only capability `c` on `bundle`: nothing is sent when it is enabled already; otherwise its ID is
    /// resolved from the portal's catalog and one PATCH sends the bundle ID's whole capability graph with it enabled.
    /// Checked by reading the bundle ID again. No legacy fallback: no recorded `.action` post enables these.
    public func enable(_ c: PortalCapabilityName, on bundle: PortalBundleID) async throws -> PortalCapabilityChange {
        let before = try await document(bundle)
        if try Self.capabilityEnabled(document: before, id: c.id, bundle: bundle.identifier) == true {
            return PortalCapabilityChange(id: c.id.uppercased(), changed: false, catalogued: false)
        }
        let (id, catalogued) = try await PortalCapabilities(portal: portal).resolve(c, for: bundle)
        if id != c.id.uppercased(), try Self.capabilityEnabled(document: before, id: id, bundle: bundle.identifier) == true {
            return PortalCapabilityChange(id: id, changed: false, catalogued: catalogued)
        }
        guard let team = await portal.teamID else {
            throw XlessError(.account, "no team is selected for the developer portal", fix: "pass --team <TEAM_ID>")
        }
        let body = try Self.enableBody(document: before, capabilityID: id, teamID: team, bundle: bundle.identifier)
        let path = "v1/bundleIds/\(bundle.id)"
        let response = try await portal.jsonAPIResponse("PATCH", path, body: body)
        if !response.isSuccess {
            let refusal = AppleWebFailure.refused(.developerPortal, method: "PATCH", path: "/services-account/\(path)", response: response, page: Self.page)
            // 5xx or a timeout: the change may have been made; the bundle ID says.
            guard response.status >= 500 || response.status == 408,
                  (try? Self.capabilityEnabled(document: try await document(bundle), id: id, bundle: bundle.identifier)) == true else { throw refusal }
            return PortalCapabilityChange(id: id, changed: true, catalogued: catalogued)
        }
        guard try Self.capabilityEnabled(document: try await document(bundle), id: id, bundle: bundle.identifier) == true else {
            throw XlessError(.account, "the developer portal accepted the change to \(bundle.identifier), but \(c.name) is not enabled on it",
                             fix: "check it at \(Self.page) (\(AppleWebFailure.undocumented))")
        }
        return PortalCapabilityChange(id: id, changed: true, catalogued: catalogued)
    }
}
