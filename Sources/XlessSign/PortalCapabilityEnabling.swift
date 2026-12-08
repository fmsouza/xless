import Foundation

/// The portal-only capabilities one bundle ID's profile lacks.
public struct PortalCapabilityNeed: Sendable, Equatable {
    public var bundleID: String
    public var capabilities: [PortalOnlyCapability]

    public init(bundleID: String, capabilities: [PortalOnlyCapability]) {
        self.bundleID = bundleID; self.capabilities = capabilities
    }
}

/// What enabling portal-only capabilities came to.
public enum PortalEnabling: Sendable, Equatable {
    /// Nothing was sent: no Apple ID session is kept, or the kept one cannot be used (why, one clause).
    case noSession(String)
    /// What this call turned on; capabilities found enabled already are left out.
    case enabled([PortalCapabilityNeed])
}

/// Enables portal-only capabilities (the App Store Connect API has no type for them) through an Apple ID web session
/// `xless auth login --keep` kept; never signs in. `SignStage` calls it when a profile still lacks a portal-only key.
public protocol PortalCapabilityEnabling: Sendable {
    func enable(_ needs: [PortalCapabilityNeed]) async throws -> PortalEnabling
}
