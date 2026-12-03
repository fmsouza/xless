import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XlessASC
import XlessStore

/// `xless release check --online`: what only the network can say.
public enum ReviewOnline {
    /// The listing's privacy policy, privacy choices and support URLs, each asked once (GET, redirects followed as
    /// `URLSessionTransport` follows them): one that answers 4xx or 5xx, or not at all, is a finding.
    public static func urls(_ m: StoreManifest, name: String, transport: any HTTPTransport) async -> [ReviewFinding] {
        var seen: Set<String> = []
        var asks: [(path: String, url: URL, text: String)] = []
        for locale in m.orderedLocales {
            let l = m.locales[locale]!
            for (file, value) in [("privacy_url.txt", l.privacyURL), ("privacy_choices_url.txt", l.privacyChoicesURL), ("support_url.txt", l.supportURL)] {
                guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, seen.insert(text).inserted,
                      let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                asks.append(("\(name)/\(locale)/\(file)", url, text))
            }
        }
        var out: [ReviewFinding] = []
        for ask in asks {
            var request = URLRequest(url: ask.url, timeoutInterval: 30)
            request.httpMethod = "GET"
            let fix = "make \(ask.text) answer (App Review opens it), or change it in \(ask.path) and `xless store push`"
            do {
                let (_, response) = try await transport.send(request)
                if response.statusCode >= 400 {
                    out.append(ReviewFinding("url-unreachable", ask.path, "\(ask.text) answers \(response.statusCode)", fix: fix))
                }
            } catch {
                out.append(ReviewFinding("url-unreachable", ask.path, "\(ask.text) does not answer (\(error))", fix: fix))
            }
        }
        return out
    }

    /// The build on App Store Connect (by the bundle's identifier, version and build number): uploaded, processed, not
    /// expired, its export compliance answered.
    public static func build(_ b: ReviewBundle, resources: ASCResources) async throws -> [ReviewFinding] {
        let info = b.app.info
        guard let bundleID = info["CFBundleIdentifier"] as? String, let version = info["CFBundleShortVersionString"] as? String,
              let number = info["CFBundleVersion"] as? String else { return [] }
        let name = "\(version)+\(number)"
        guard let app = try await ASCApps(resources: resources).find(bundleID: bundleID) else {
            return [ReviewFinding("build-state", b.app.infoPath, "there is no app \(bundleID) on App Store Connect (that this API key sees)",
                                  fix: "create it (`xless apps create`), or check --team", severity: .warning)]
        }
        let builds = ASCBuilds(resources: resources)
        guard let found = try await builds.find(version: version, number: number, appID: app.id, platform: BuildPlatform(rawValue: b.platform)) else {
            return [ReviewFinding("build-state", b.app.infoPath, "build \(name) is not on App Store Connect",
                                  fix: "upload it (`xless run`, or `xless upload`); a build just uploaded appears a few minutes later", severity: .warning)]
        }
        var out: [ReviewFinding] = []
        let id = "build \(name) (\(found.id))"
        if found.build.isExpired {
            out.append(ReviewFinding("build-state", b.app.infoPath, "\(id) has expired", fix: "upload a new build with a higher build number"))
        } else {
            switch found.build.processingState {
            case "VALID": break
            case "PROCESSING", "":
                out.append(ReviewFinding("build-state", b.app.infoPath, "\(id) is still processing", fix: "`xless builds wait \(found.id)`", severity: .warning))
            case let state:
                out.append(ReviewFinding("build-state", b.app.infoPath, "\(id) is \(state.lowercased())", fix: "read Apple's email about it, fix the build and upload it again"))
            }
        }
        if found.build.attributes.usesNonExemptEncryption == nil, found.encryptionDeclarationID == nil {
            out.append(ReviewFinding("build-state", b.app.infoPath, "the export compliance of \(id) is not answered",
                                     fix: "`xless builds update \(found.id) --uses-non-exempt-encryption false` (or true), or ITSAppUsesNonExemptEncryption in Info.plist"))
        }
        return out
    }
}
