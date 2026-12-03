import Foundation
import XlessMachO
import XlessStore

/// What `xless release check` reads; any part may be missing, and the rules that need it are then listed as not checked.
public struct ReviewInput {
    public var bundle: ReviewBundle?
    public var manifest: StoreManifest?
    /// How findings name the manifest directory (`appstore`).
    public var manifestName: String
    /// Rule → why its findings do not apply (app.yml's `reviewCheck.ignore`, `--ignore`).
    public var ignore: [String: String]
    /// What `--online` found; nil: not online.
    public var online: [ReviewFinding]?
    /// What was looked at online (`App Store Connect`, `the listing's URLs`).
    public var onlineChecked: [String]
    /// Why the build was not read (no build found…), listed as not checked.
    public var buildNote: String?
    public var today: Date

    public init(bundle: ReviewBundle? = nil, manifest: StoreManifest? = nil, manifestName: String = "appstore", ignore: [String: String] = [:],
                online: [ReviewFinding]? = nil, onlineChecked: [String] = [], buildNote: String? = nil, today: Date = Date()) {
        self.bundle = bundle; self.manifest = manifest; self.manifestName = manifestName; self.ignore = ignore; self.online = online
        self.onlineChecked = onlineChecked; self.buildNote = buildNote; self.today = today
    }
}

public enum ReviewCheck {
    /// Runs every rule that has what it reads.
    public static func run(_ input: ReviewInput) -> ReviewReport {
        var found: [ReviewFinding] = []
        var notChecked: [ReviewNotChecked] = []
        var checked: [String] = []
        let sdks = input.bundle.map(Self.sdks) ?? []
        if let b = input.bundle {
            checked.append("the build \(b.path)")
            var r = BundleRules(bundle: b, sdks: sdks, today: input.today)
            found += r.run()
            notChecked += r.notChecked
            if let m = input.manifest { found += BundleRules.withListing(b, sdks: sdks, m, name: input.manifestName) }
        } else {
            notChecked.append(.init(cites: "build", what: "the build's contents: \(input.buildNote ?? "no build was given")"))
        }
        if let m = input.manifest {
            checked.append("the listing \(input.manifestName)/")
            found += ListingRules(manifest: m, name: input.manifestName, bundle: input.bundle).run()
        } else {
            notChecked.append(.init(cites: "listing", what: "the App Store listing: no \(input.manifestName)/ directory was read"))
        }
        if let online = input.online {
            checked += input.onlineChecked
            found += online
        } else {
            notChecked.append(.init(cites: "online", what: "App Store Connect and the listing's URLs (--online)"))
        }
        notChecked += ReviewRules.notChecked

        var findings: [ReviewFinding] = [], ignored: [ReviewReport.Ignored] = []
        for f in found {
            if let reason = input.ignore[f.rule] { ignored.append(.init(finding: f, reason: reason)) } else { findings.append(f) }
        }
        for rule in input.ignore.keys.sorted() where ReviewRules.rule(rule) == nil {
            findings.append(ReviewFinding(rule: "unknown-ignore", severity: .warning, cites: "xless", path: "\(input.manifestName)/app.yml",
                                          message: "reviewCheck.ignore names \(rule), which is not a rule of xless release check",
                                          fix: "use a rule's name as findings print it (docs/release-check.md lists them)"))
        }
        let age = Int(input.today.timeIntervalSince(ReviewRules.written) / 86400)
        return ReviewReport(findings: findings, ignored: ignored, notChecked: notChecked, checked: checked,
                            stale: age > ReviewRules.staleAfterDays, age: age)
    }

    /// The SDKs the bundle holds (by framework or class name), each with where it was seen.
    static func sdks(_ b: ReviewBundle) -> [(sdk: ReviewRules.SDK, path: String)] {
        var out: [(ReviewRules.SDK, String)] = []
        for sdk in ReviewRules.sdks {
            for c in b.components {
                let names = c.kind == .framework ? [((c.path as NSString).lastPathComponent as NSString).deletingPathExtension] : []
                let classes = c.classNames.union((c.imports.union(c.defines)).compactMap { $0.hasPrefix("_OBJC_CLASS_$_") ? String($0.dropFirst(14)) : nil })
                if !sdk.frameworks.isDisjoint(with: names) || !sdk.frameworks.isDisjoint(with: c.linkedNames) || !sdk.classes.isDisjoint(with: classes) {
                    out.append((sdk, c.executablePath ?? c.path))
                    break
                }
            }
        }
        return out
    }
}

// MARK: - The build

struct BundleRules {
    let bundle: ReviewBundle
    let sdks: [(sdk: ReviewRules.SDK, path: String)]
    let today: Date
    var notChecked: [ReviewNotChecked] = []

    init(bundle: ReviewBundle, sdks: [(sdk: ReviewRules.SDK, path: String)], today: Date) { self.bundle = bundle; self.sdks = sdks; self.today = today }

    var app: ReviewBundle.Component { bundle.app }

    mutating func run() -> [ReviewFinding] {
        var out: [ReviewFinding] = []
        out += purposeStrings()
        out += vaguePurposeStrings()
        out += privacyManifests()
        out += uiWebView()
        out += signing()
        out += sdk()
        out += transportSecurity()
        out += encryptionKey()
        out += hosts()
        out += intelOnly()
        out += tracking()
        out += login()
        return out
    }

    /// The Info.plist that speaks for a component: an extension's own, the app's for the app and its frameworks.
    func info(for c: ReviewBundle.Component) -> (plist: [String: Any], path: String) {
        c.kind == .appex ? (c.info, c.infoPath) : (app.info, app.infoPath)
    }

    func purposeStrings() -> [ReviewFinding] {
        var out: [ReviewFinding] = [], seen: Set<String> = []
        for c in bundle.components where c.executablePath != nil {
            let (plist, path) = info(for: c)
            var needs: [(why: String, keys: [String], what: String)] = []
            for p in ReviewRules.purposeFrameworks where c.linked.contains(where: { $0.contains("/System/Library/Frameworks/\(p.framework).framework/") }) {
                needs.append(("links \(p.framework)", p.keys, p.what))
            }
            for p in ReviewRules.purposeSymbols where c.imports.contains(p.symbol) {
                needs.append(("uses \(p.symbol.replacingOccurrences(of: "_OBJC_CLASS_$_", with: ""))", p.keys, p.what))
            }
            for n in needs where !n.keys.contains(where: { plist[$0] != nil }) && seen.insert("\(path) \(n.keys[0])").inserted {
                let others = n.keys.count > 1 ? " (or \(n.keys.dropFirst().joined(separator: ", ")))" : ""
                out.append(ReviewFinding("purpose-string-missing", path, "\(c.executablePath!) \(n.why) and Info.plist has no \(n.keys[0])\(others)",
                                         fix: "add \(n.keys[0]) saying what the app uses \(n.what) for; App Store Connect refuses the build without it"))
            }
        }
        return out
    }

    func vaguePurposeStrings() -> [ReviewFinding] {
        var out: [ReviewFinding] = []
        for c in bundle.components where c.kind != .framework {
            for key in c.info.keys.sorted() where key.hasPrefix("NS") && key.hasSuffix("UsageDescription") {
                guard let text = (c.info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                let lower = text.lowercased()
                if text.isEmpty || text.contains("$(") {
                    out.append(ReviewFinding("purpose-string-vague", c.infoPath, "\(key) is \(text.isEmpty ? "empty" : "\"\(text)\", a build setting never filled in")",
                                             fix: "say what the app does with it, in a sentence the user reads in the permission prompt", severity: .error))
                } else if text.count < 20 || ["todo", "tbd", "placeholder", "lorem", "usage description"].contains(where: lower.contains) {
                    out.append(ReviewFinding("purpose-string-vague", c.infoPath, "\(key) is \"\(text)\", which does not say what the data is used for",
                                             fix: "say what the app does with it and why, e.g. \"Takes a photo of a receipt to attach it to an expense\""))
                }
            }
        }
        return out
    }

    /// The categories a privacy manifest declares with at least one reason.
    static func declared(_ manifest: [String: Any]?) -> Set<String> {
        let types = manifest?["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        return Set(types.compactMap { t in
            guard let type = t["NSPrivacyAccessedAPIType"] as? String, !((t["NSPrivacyAccessedAPITypeReasons"] as? [Any]) ?? []).isEmpty else { return nil }
            return type
        })
    }

    func privacyManifests() -> [ReviewFinding] {
        var out: [ReviewFinding] = []
        let appLevel = bundle.resourceManifests.reduce(Self.declared(app.privacyManifest)) { $0.union(Self.declared($1.plist)) }
        for c in bundle.components {
            guard let exe = c.executablePath else { continue }
            // `_stat$INODE64` (an Intel Mac's) is `_stat`.
            let used = Set(c.imports.map { $0.hasPrefix("_OBJC_") ? $0 : String($0.prefix { $0 != "$" }) })
            let own = Self.declared(c.privacyManifest)
            for r in ReviewRules.requiredReasons {
                let symbols = used.intersection(r.symbols)
                guard !symbols.isEmpty, !own.contains(r.category), c.kind == .appex || !appLevel.contains(r.category) else { continue }
                let shown = symbols.sorted().prefix(3).joined(separator: ", ")
                let whose = c.kind == .app ? "the app's" : "\((c.path as NSString).lastPathComponent)'s (or the app's)"
                out.append(ReviewFinding("privacy-manifest", exe, "uses \(r.what) APIs (\(shown)) and no privacy manifest declares \(r.category) with a reason",
                                         fix: "add it to \(whose) PrivacyInfo.xcprivacy under NSPrivacyAccessedAPITypes, with the reason that applies (developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)",
                                         severity: bundle.platform == "MAC_OS" ? .warning : .error))
            }
        }
        return out
    }

    func uiWebView() -> [ReviewFinding] {
        bundle.components.filter { $0.imports.contains("_OBJC_CLASS_$_UIWebView") || $0.defines.contains("_OBJC_CLASS_$_UIWebView") }.map {
            ReviewFinding("uiwebview", $0.executablePath ?? $0.path, "references UIWebView",
                          fix: "use WKWebView (update the SDK that brings UIWebView in)")
        }
    }

    mutating func signing() -> [ReviewFinding] {
        var out: [ReviewFinding] = []
        let fix = "sign it for the App Store: a distribution certificate and an App Store profile (`xless sign`, docs/signing-and-testflight.md)"
        guard let e = app.entitlements, app.signed else {
            notChecked.append(.init(cites: "2.1", what: "the signature: \(bundle.path) is not signed (check the signed build, .xless/build/<platform>/signed/)"))
            return out
        }
        let exe = app.executablePath ?? app.path
        if e["get-task-allow"] as? Bool == true || e["com.apple.security.get-task-allow"] as? Bool == true { out.append(ReviewFinding("development-signing", exe, "is signed with get-task-allow (a development signature)", fix: fix)) }
        if e["aps-environment"] as? String == "development" || e["com.apple.developer.aps-environment"] as? String == "development" {
            out.append(ReviewFinding("development-signing", exe, "is signed for the development push environment", fix: fix))
        }
        if bundle.developmentProfile {
            out.append(ReviewFinding("development-signing", "\(bundle.path)/embedded.mobileprovision", "the provisioning profile lists devices (development, ad hoc or enterprise)", fix: fix))
        }
        return out
    }

    func sdk() -> [ReviewFinding] {
        let exe = app.executablePath ?? app.path
        if bundle.simulator {
            return [ReviewFinding("sdk-version", exe, "is built for the simulator", fix: "build for a device (`xless run` without --destination simulator)")]
        }
        guard let v = app.buildVersion, let steps = ReviewRules.minimumSDKs[bundle.platform] else { return [] }
        let day = String(ISO8601DateFormatter().string(from: today).prefix(10))
        guard let need = steps.last(where: { $0.since <= day }), let minimum = try? MachO.encodeVersion(need.sdk), v.sdk < minimum else { return [] }
        return [ReviewFinding("sdk-version", exe, "is built with the \(MachO.decodeVersion(v.sdk)) SDK; since \(need.since) App Store Connect takes builds made with the \(need.name) SDK or later",
                              fix: "build with an Xcode that has the \(need.name) SDK (`xless setup`, docs/xcode-versions.md)")]
    }

    func transportSecurity() -> [ReviewFinding] {
        guard let ats = app.info["NSAppTransportSecurity"] as? [String: Any], ats["NSAllowsArbitraryLoads"] as? Bool == true else { return [] }
        return [ReviewFinding("arbitrary-loads", app.infoPath, "NSAppTransportSecurity sets NSAllowsArbitraryLoads",
                              fix: "allow plain HTTP only for the domains that need it (NSExceptionDomains), or tell App Review why in review.notes")]
    }

    func encryptionKey() -> [ReviewFinding] {
        guard app.info["ITSAppUsesNonExemptEncryption"] == nil else { return [] }
        return [ReviewFinding("encryption-key", app.infoPath, "has no ITSAppUsesNonExemptEncryption: each build waits for its export compliance answer",
                              fix: "add ITSAppUsesNonExemptEncryption (false when the app uses only exempt encryption, such as HTTPS)")]
    }

    func hosts() -> [ReviewFinding] {
        var unreachable: [String: [String]] = [:], literal: [String: [String]] = [:]
        var order: [String] = []
        for (path, url) in bundle.urls {
            guard let host = ReviewText.host(of: url), !host.hasSuffix("apple.com") else { continue }
            if !order.contains(path) { order.append(path) }
            if let why = ReviewText.unreachable(host) { unreachable[path, default: []].append("\(url) (\(why))") }
            else if ReviewText.ipv4(host) != nil { literal[path, default: []].append(url) }
        }
        func shown(_ list: [String]) -> String {
            let unique = list.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return unique.prefix(3).joined(separator: ", ") + (unique.count > 3 ? " and \(unique.count - 3) more" : "")
        }
        var out: [ReviewFinding] = []
        for path in order {
            if let list = unreachable[path] {
                out.append(ReviewFinding("debug-host", path, "points at \(shown(list))",
                                         fix: "build the release with the production server's URL; App Review uses the app from Apple's network"))
            }
            if let list = literal[path] {
                out.append(ReviewFinding("ipv4-literal", path, "names an IPv4 address: \(shown(list))",
                                         fix: "use a host name, so that the app works on an IPv6-only network"))
            }
        }
        return out
    }

    func intelOnly() -> [ReviewFinding] {
        guard bundle.platform == "MAC_OS", !app.archs.isEmpty, !app.archs.contains("arm64") else { return [] }
        return [ReviewFinding("intel-only", app.executablePath ?? app.path, "has only \(app.archs.joined(separator: ", ")) code",
                              fix: "build it universal (arm64 and x86_64)")]
    }

    func tracking() -> [ReviewFinding] {
        let trackers = sdks.filter { $0.sdk.kind == .tracking }
        guard !trackers.isEmpty, app.info["NSUserTrackingUsageDescription"] == nil else { return [] }
        return [ReviewFinding("tracking-without-att", trackers[0].path,
                              "\(trackers.map(\.sdk.name).joined(separator: ", ")) \(trackers.count == 1 ? "is" : "are") in the app, and it never asks for permission to track (no NSUserTrackingUsageDescription)",
                              fix: "ask with App Tracking Transparency before tracking, or set the SDK not to track and say so in App Privacy")]
    }

    /// Sign in with Apple: its entitlement, or its provider's class.
    var signsInWithApple: Bool {
        app.entitlements?["com.apple.developer.applesignin"] != nil
            || bundle.components.contains { $0.imports.contains("_OBJC_CLASS_$_ASAuthorizationAppleIDProvider") }
    }

    func login() -> [ReviewFinding] {
        let logins = sdks.filter { $0.sdk.kind == .login }
        guard !logins.isEmpty, !signsInWithApple else { return [] }
        return [ReviewFinding("login-without-siwa", logins[0].path, "\(logins.map(\.sdk.name).joined(separator: ", ")) signs users in, and Sign in with Apple is not in the app",
                              fix: "offer Sign in with Apple (or another login that meets guideline 4.8) next to it")]
    }

    /// The rules that read the build and the listing together.
    static func withListing(_ b: ReviewBundle, sdks: [(sdk: ReviewRules.SDK, path: String)], _ m: StoreManifest, name: String) -> [ReviewFinding] {
        var out: [ReviewFinding] = []
        let appYML = "\(name)/app.yml"
        let rules = BundleRules(bundle: b, sdks: sdks, today: Date())
        let signIn = sdks.filter { $0.sdk.kind == .login || $0.sdk.kind == .account }.map(\.sdk.name) + (rules.signsInWithApple ? ["Sign in with Apple"] : [])
        let notes = m.app.review?.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !signIn.isEmpty, m.app.review?.demoAccount?.required != true, notes.isEmpty {
            out.append(ReviewFinding("demo-account", appYML, "the app signs users in (\(signIn.joined(separator: ", "))), and app.yml gives App Review no demo account and no review notes",
                                     fix: "add review.demoAccount (required: true, name, passwordSecret), or say in review.notes how to use the app without an account"))
        }
        if let privacy = m.app.privacy {
            let trackers = sdks.filter { $0.sdk.kind == .tracking }.map(\.sdk.name)
            let analytics = sdks.filter { $0.sdk.kind == .analytics }.map(\.sdk.name)
            if privacy.collectsData == false, !(trackers + analytics).isEmpty {
                out.append(ReviewFinding("privacy-label", appYML, "privacy says the app collects no data, and \((trackers + analytics).joined(separator: ", ")) \(trackers.count + analytics.count == 1 ? "is" : "are") in it",
                                         fix: "declare what the SDKs collect under privacy.data (their documentation lists it), then `xless store privacy push`"))
            } else if privacy.collectsData == true, !trackers.isEmpty, !(privacy.data ?? []).contains(where: { $0.tracking == true }) {
                out.append(ReviewFinding("privacy-label", appYML, "\(trackers.joined(separator: ", ")) \(trackers.count == 1 ? "is" : "are") in the app, and privacy declares no data used to track",
                                         fix: "set tracking: true on the data the SDKs track with, or set them not to track"))
            }
        }
        return out
    }
}

// MARK: - The listing

struct ListingRules {
    let manifest: StoreManifest
    let name: String
    let bundle: ReviewBundle?

    func run() -> [ReviewFinding] { otherPlatforms() + trademarks() + placeholders() + subscriptionTerms() }

    /// Every text field of every locale: (path, file, text).
    var texts: [(path: String, file: String, text: String)] {
        manifest.orderedLocales.flatMap { locale in
            [("name.txt", \LocaleListing.name), ("subtitle.txt", \.subtitle), ("keywords.txt", \.keywords), ("description.txt", \.description),
             ("promotional_text.txt", \.promotionalText), ("whats_new.txt", \.whatsNew)].compactMap { file, field in
                manifest.locales[locale]![keyPath: field].map { ("\(name)/\(locale)/\(file)", file, $0) }
            }
        }
    }

    func otherPlatforms() -> [ReviewFinding] {
        texts.compactMap { t in
            let named = ReviewRules.otherPlatforms.filter { ReviewText.contains(t.text, word: $0) }
            return named.isEmpty ? nil : ReviewFinding("other-platforms", t.path, "names \(named.joined(separator: ", "))",
                                                       fix: "describe the app on Apple's platforms only; leave other platforms and stores out of the listing")
        }
    }

    func trademarks() -> [ReviewFinding] {
        texts.filter { ["name.txt", "subtitle.txt", "keywords.txt"].contains($0.file) }.compactMap { t in
            let named = ReviewRules.appleTrademarks.filter { ReviewText.contains(t.text, word: $0) }
            return named.isEmpty ? nil : ReviewFinding("apple-trademarks", t.path, "uses \(named.joined(separator: ", "))",
                                                       fix: "leave Apple's trademarks out of the name, subtitle and keywords (\"for iPhone\" belongs in the description, if anywhere)")
        }
    }

    func placeholders() -> [ReviewFinding] {
        var all = texts.map { ($0.path, $0.text) }
        if let b = bundle {
            for key in ["CFBundleDisplayName", "CFBundleName"] { if let v = b.app.info[key] as? String { all.append(("\(b.app.infoPath) \(key)", v)) } }
        }
        return all.compactMap { path, text in
            if text.range(of: "lorem ipsum", options: .caseInsensitive) != nil {
                return ReviewFinding("placeholder-text", path, "holds lorem ipsum", fix: "write the real text")
            }
            let words = ["TODO", "TBD", "FIXME", "placeholder"].filter { ReviewText.contains(text, word: $0) }
            return words.isEmpty ? nil : ReviewFinding("placeholder-text", path, "holds \(words.joined(separator: ", "))", fix: "write the real text", severity: .warning)
        }
    }

    func subscriptionTerms() -> [ReviewFinding] {
        guard manifest.products.groups.values.contains(where: { !$0.subscriptions.isEmpty }) else { return [] }
        if case .custom? = manifest.app.eula { return [] }
        let linked = manifest.locales.values.contains { l in
            let d = (l.description ?? "").lowercased()
            return ["terms of use", "terms of service", "terms and conditions", "eula", "apple.com/legal/internet-services/itunes"].contains(where: d.contains)
        }
        guard !linked else { return [] }
        let locale = manifest.app.primaryLocale ?? manifest.orderedLocales.first ?? "en-US"
        return [ReviewFinding("subscription-terms", "\(name)/\(locale)/description.txt", "the app sells subscriptions, and no description links the Terms of Use (EULA)",
                              fix: "end the description with a Terms of Use link (Apple's standard EULA: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/), or give a custom eula in app.yml")]
    }
}
