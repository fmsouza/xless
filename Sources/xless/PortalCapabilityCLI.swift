import Foundation
import XlessAppleID
import XlessASC
import XlessCore
import XlessSign

// Portal-only capabilities (Increased Memory Limit, App Attest, …), which App Store Connect's API has no type for: enabled
// through the Apple ID web session, by `xless bundle-ids capabilities <bundle-id> enable <ID>` (`PortalCapabilityCLI`).

extension PortalOnlyCapability {
    /// What XlessAppleID needs to know of it.
    var portalName: PortalCapabilityName { PortalCapabilityName(id: id, name: name, entitlement: key, idRecorded: idRecorded) }
}

/// The developer portal calls behind the command, a seam for tests.
protocol PortalCapabilityPortal: Sendable {
    func bundle(_ argument: String) async throws -> PortalBundleID
    func enable(_ c: PortalCapabilityName, on bundle: PortalBundleID) async throws -> PortalCapabilityChange
}

/// The developer portal through an Apple ID web session.
struct WebPortalCapabilities: PortalCapabilityPortal {
    let portal: PortalWebClient
    func bundle(_ argument: String) async throws -> PortalBundleID { try await PortalBundleIDs(portal: portal).resolve(argument) }
    func enable(_ c: PortalCapabilityName, on bundle: PortalBundleID) async throws -> PortalCapabilityChange {
        try await PortalBundleIDs(portal: portal).enable(c, on: bundle)
    }
}

/// `--json` of an enable.
struct PortalCapabilityEnabled: Encodable {
    let bundleId: String
    let capability: String
    let name: String
    let changed: Bool
}

/// What `xless bundle-ids capabilities <bundle-id> enable <PORTAL_CAPABILITY>` does once its session is open; returns what
/// goes to standard output and says the notes on standard error.
struct PortalCapabilityCLI {
    let portal: any PortalCapabilityPortal
    var json = false
    var say: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

    func enable(_ c: PortalOnlyCapability, on argument: String) async throws -> String {
        let bundle = try await portal.bundle(argument)
        let change = try await portal.enable(c.portalName, on: bundle)
        let id = TerminalText.escaped(change.id), identifier = TerminalText.escaped(bundle.identifier)
        if change.changed {
            if !change.catalogued { say("note: the developer portal's list of capabilities could not be read; xless sent the ID it knows, \(id)") }
            say("note: provisioning profiles made before this do not carry it until they are regenerated (the sign stage regenerates its own)")
        }
        if json { return try ASCOutput.json(PortalCapabilityEnabled(bundleId: bundle.identifier, capability: change.id, name: c.name, changed: change.changed)) }
        return change.changed
            ? "enabled \(id) (\(c.name)) on \(identifier) through the Apple ID web session\n"
            : "\(id) is already enabled on \(identifier); nothing was sent\n"
    }
}
