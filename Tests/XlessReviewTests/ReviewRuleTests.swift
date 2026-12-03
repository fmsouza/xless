import Foundation
import Testing
@testable import XlessMachO
import XlessStore
@testable import XlessReview

/// A bundle built in memory: by default one no rule finds anything in.
struct TestBundle {
    var info: [String: Any] = ["CFBundleExecutable": "Hello", "CFBundleIdentifier": "com.example.hello", "CFBundleShortVersionString": "1.2",
                               "CFBundleVersion": "42", "ITSAppUsesNonExemptEncryption": false, "CFBundleDisplayName": "Hello"]
    var linked: [String] = ["/usr/lib/libSystem.B.dylib", "/System/Library/Frameworks/UIKit.framework/UIKit"]
    var imports: Set<String> = []
    var classNames: Set<String> = []
    var privacy: [String: Any]? = FakeApp.privacy([])
    var signed = true
    var entitlements: [String: Any]? = ["application-identifier": "ABCDE12345.com.example.hello", "aps-environment": "production"]
    var frameworks: [ReviewBundle.Component] = []
    var resourceManifests: [(path: String, plist: [String: Any])] = []
    var urls: [(path: String, url: String)] = [("Hello.app/Hello", "https://api.example.com/v1")]
    var platform = "IOS"
    var simulator = false
    var developmentProfile = false
    var archs = ["arm64"]
    var sdk = "26.0"

    static func framework(_ name: String, imports: Set<String> = [], classNames: Set<String> = [], privacy: [String: Any]? = nil) -> ReviewBundle.Component {
        ReviewBundle.Component(kind: .framework, path: "Hello.app/Frameworks/\(name).framework", info: ["CFBundleExecutable": name],
                               infoPath: "Hello.app/Frameworks/\(name).framework/Info.plist", executablePath: "Hello.app/Frameworks/\(name).framework/\(name)",
                               imports: imports, classNames: classNames, archs: ["arm64"],
                               privacyManifest: privacy, privacyManifestPath: privacy == nil ? nil : "Hello.app/Frameworks/\(name).framework/PrivacyInfo.xcprivacy")
    }

    var bundle: ReviewBundle {
        let platformValue: UInt32 = platform == "MAC_OS" ? 1 : 2
        let app = ReviewBundle.Component(kind: .app, path: "Hello.app", info: info, infoPath: "Hello.app/Info.plist", executablePath: "Hello.app/Hello",
                                         imports: imports, linked: linked, classNames: classNames, archs: archs,
                                         buildVersion: BuildVersion(cpuType: 0x0100000c, platform: platformValue, minos: 0x110000, sdk: try! MachO.encodeVersion(sdk)),
                                         signed: signed, entitlements: signed ? entitlements : nil,
                                         privacyManifest: privacy, privacyManifestPath: privacy == nil ? nil : "Hello.app/PrivacyInfo.xcprivacy")
        return ReviewBundle(path: "Hello.app", components: [app] + frameworks, resourceManifests: resourceManifests, urls: urls, platform: platform,
                            simulator: simulator, developmentProfile: developmentProfile)
    }
}

/// A listing no rule finds anything in.
func cleanManifest() -> StoreManifest {
    var app = AppYAML()
    app.bundleID = "com.example.hello"
    app.platform = "IOS"
    app.primaryLocale = "en-US"
    app.privacy = .init(collectsData: true, data: [.init(category: "CRASH_DATA", purposes: ["APP_FUNCTIONALITY"], linkedToYou: false, tracking: false)])
    app.review = .init(notes: "Tap Start; no account is needed.")
    let listing = LocaleListing(name: "Hello Notes", subtitle: "Notes that stay short", privacyURL: "https://example.com/privacy",
                                description: "Write short notes and find them again.", keywords: "notes,short,memo",
                                supportURL: "https://example.com/support")
    return StoreManifest(app: app, locales: ["en-US": listing])
}

func check(_ b: TestBundle? = TestBundle(), _ m: StoreManifest? = cleanManifest(), ignore: [String: String] = [:],
           today: Date = ReviewRules.written) -> ReviewReport {
    ReviewCheck.run(ReviewInput(bundle: b?.bundle, manifest: m, ignore: ignore, today: today))
}

func rules(_ r: ReviewReport) -> Set<String> { Set(r.findings.map(\.rule)) }

/// Each offline rule: an input that trips it, and one that does not (the clean bundle and listing, changed as little
/// as can be from the first).
nonisolated(unsafe) let cases: [String: (trips: () -> ReviewReport, passes: () -> ReviewReport)] = [
    "purpose-string-missing": ({
        var b = TestBundle(); b.linked.append("/System/Library/Frameworks/CoreLocation.framework/CoreLocation"); return check(b)
    }, {
        var b = TestBundle(); b.linked.append("/System/Library/Frameworks/CoreLocation.framework/CoreLocation")
        b.info["NSLocationWhenInUseUsageDescription"] = "Shows the notes written near where you are"; return check(b)
    }),
    "purpose-string-vague": ({
        var b = TestBundle(); b.info["NSCameraUsageDescription"] = "Camera"; return check(b)
    }, {
        var b = TestBundle(); b.info["NSCameraUsageDescription"] = "Takes a photo of a page to attach it to a note"; return check(b)
    }),
    "privacy-manifest": ({
        var b = TestBundle(); b.imports = ["_OBJC_CLASS_$_NSUserDefaults"]; return check(b)
    }, {
        var b = TestBundle(); b.imports = ["_OBJC_CLASS_$_NSUserDefaults"]; b.privacy = FakeApp.privacy(["NSPrivacyAccessedAPICategoryUserDefaults"]); return check(b)
    }),
    "uiwebview": ({
        var b = TestBundle(); b.frameworks = [TestBundle.framework("Old", imports: ["_OBJC_CLASS_$_UIWebView"])]; return check(b)
    }, {
        var b = TestBundle(); b.frameworks = [TestBundle.framework("New", imports: ["_OBJC_CLASS_$_WKWebView"])]; return check(b)
    }),
    "development-signing": ({
        var b = TestBundle(); b.entitlements?["get-task-allow"] = true; return check(b)
    }, {
        var b = TestBundle(); b.entitlements?["get-task-allow"] = false; return check(b)
    }),
    "sdk-version": ({
        var b = TestBundle(); b.sdk = "18.5"; return check(b)
    }, {
        var b = TestBundle(); b.sdk = "26.1"; return check(b)
    }),
    "arbitrary-loads": ({
        var b = TestBundle(); b.info["NSAppTransportSecurity"] = ["NSAllowsArbitraryLoads": true]; return check(b)
    }, {
        var b = TestBundle(); b.info["NSAppTransportSecurity"] = ["NSExceptionDomains": ["example.com": [:]]]; return check(b)
    }),
    "encryption-key": ({
        var b = TestBundle(); b.info["ITSAppUsesNonExemptEncryption"] = nil; return check(b)
    }, {
        var b = TestBundle(); b.info["ITSAppUsesNonExemptEncryption"] = true; return check(b)
    }),
    "debug-host": ({
        var b = TestBundle(); b.urls.append(("Hello.app/main.jsbundle", "http://localhost:8081/index.bundle")); return check(b)
    }, {
        var b = TestBundle(); b.urls.append(("Hello.app/main.jsbundle", "https://cdn.example.com/index.bundle")); return check(b)
    }),
    "ipv4-literal": ({
        var b = TestBundle(); b.urls.append(("Hello.app/Hello", "http://203.0.113.7/api")); return check(b)
    }, {
        var b = TestBundle(); b.urls.append(("Hello.app/Hello", "http://api.example.com/api")); return check(b)
    }),
    "intel-only": ({
        var b = TestBundle(); b.platform = "MAC_OS"; b.archs = ["x86_64"]; return check(b)
    }, {
        var b = TestBundle(); b.platform = "MAC_OS"; b.archs = ["x86_64", "arm64"]; return check(b)
    }),
    "tracking-without-att": ({
        var b = TestBundle(); b.frameworks = [TestBundle.framework("GoogleMobileAds")]; return check(b, nil)
    }, {
        var b = TestBundle(); b.frameworks = [TestBundle.framework("GoogleMobileAds")]
        b.info["NSUserTrackingUsageDescription"] = "Shows you ads that match what you like"; return check(b, nil)
    }),
    "login-without-siwa": ({
        var b = TestBundle(); b.classNames = ["GIDSignIn"]; return check(b)
    }, {
        var b = TestBundle(); b.classNames = ["GIDSignIn"]; b.entitlements?["com.apple.developer.applesignin"] = ["Default"]; return check(b)
    }),
    "demo-account": ({
        var b = TestBundle(); b.entitlements?["com.apple.developer.applesignin"] = ["Default"]
        var m = cleanManifest(); m.app.review = nil; return check(b, m)
    }, {
        var b = TestBundle(); b.entitlements?["com.apple.developer.applesignin"] = ["Default"]
        var m = cleanManifest(); m.app.review = .init(demoAccount: .init(required: true, name: "review@example.com", passwordSecret: "DEMO")); return check(b, m)
    }),
    "privacy-label": ({
        var b = TestBundle(); b.frameworks = [TestBundle.framework("FirebaseAnalytics")]
        var m = cleanManifest(); m.app.privacy = .init(collectsData: false); return check(b, m)
    }, {
        var b = TestBundle(); b.frameworks = [TestBundle.framework("FirebaseAnalytics")]; return check(b)
    }),
    "other-platforms": ({
        var m = cleanManifest(); m.locales["en-US"]!.description = "Also on Android."; return check(nil, m)
    }, {
        var m = cleanManifest(); m.locales["en-US"]!.description = "Also on iPad."; return check(nil, m)
    }),
    "apple-trademarks": ({
        var m = cleanManifest(); m.locales["en-US"]!.name = "Notes for iPhone"; return check(nil, m)
    }, {
        var m = cleanManifest(); m.locales["en-US"]!.name = "Hello Notes"; return check(nil, m)
    }),
    "placeholder-text": ({
        var m = cleanManifest(); m.locales["en-US"]!.description = "Lorem ipsum dolor sit amet."; return check(nil, m)
    }, {
        var m = cleanManifest(); m.locales["en-US"]!.description = "Write short notes."; return check(nil, m)
    }),
    "subscription-terms": ({
        var m = cleanManifest(); m.products.groups["pro"] = SubscriptionGroupDir(subscriptions: ["com.example.pro": SubscriptionYAML()]); return check(nil, m)
    }, {
        var m = cleanManifest(); m.products.groups["pro"] = SubscriptionGroupDir(subscriptions: ["com.example.pro": SubscriptionYAML()])
        m.locales["en-US"]!.description = "Write short notes.\nTerms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"; return check(nil, m)
    }),
]

@Test func theCleanBuildAndListingTripNothing() {
    let r = check()
    #expect(r.findings.isEmpty, "\(r.text)")
    #expect(r.verdict == .clear)
}

@Test func everyRuleHasAPositiveAndANegativeCase() {
    let offline = Set(ReviewRules.all.filter { $0.source != .online }.map(\.id))
    #expect(Set(cases.keys) == offline)
    for (rule, c) in cases.sorted(by: { $0.key < $1.key }) {
        let tripped = c.trips()
        #expect(rules(tripped) == [rule], "\(rule) trips only itself:\n\(tripped.text)")
        let passed = c.passes()
        #expect(!rules(passed).contains(rule), "\(rule) does not trip:\n\(passed.text)")
    }
}

@Test func everyRuleCitesWhereItComesFrom() {
    #expect(Set(ReviewRules.all.map(\.id)).count == ReviewRules.all.count)
    for rule in ReviewRules.all {
        #expect(!rule.cites.isEmpty && !rule.summary.isEmpty, "\(rule.id)")
        #expect(rule.id.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil, "\(rule.id)")
    }
}

@Test func anErrorBlocksAndAWarningDoesNot() {
    var b = TestBundle(); b.imports = ["_stat"]
    let blocked = check(b)
    #expect(blocked.verdict == .blocked && blocked.errors == 1)
    #expect(blocked.findings.first?.line == "error: privacy-manifest [ITMS-91053, 5.1.1] Hello.app/Hello: uses file timestamp APIs (_stat) and no privacy manifest declares NSPrivacyAccessedAPICategoryFileTimestamp with a reason — add it to the app's PrivacyInfo.xcprivacy under NSPrivacyAccessedAPITypes, with the reason that applies (developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)")
    var w = TestBundle(); w.info["ITSAppUsesNonExemptEncryption"] = nil
    let warned = check(w)
    #expect(warned.verdict == .clear && warned.errors == 0 && warned.warnings == 1)
}

@Test func aMacAppMissingAPrivacyManifestIsAWarning() {
    var b = TestBundle(); b.platform = "MAC_OS"; b.imports = ["_stat$INODE64"]; b.archs = ["arm64", "x86_64"]
    let r = check(b)
    #expect(r.findings.map(\.rule) == ["privacy-manifest"] && r.findings.first?.severity == .warning)
}

@Test func aFrameworkMayDeclareItsOwnReasonsOrLeaveThemToTheApp() {
    var own = TestBundle(); own.frameworks = [TestBundle.framework("Kit", imports: ["_mach_absolute_time"], privacy: FakeApp.privacy(["NSPrivacyAccessedAPICategorySystemBootTime"]))]
    #expect(check(own).findings.isEmpty)
    var app = TestBundle(); app.frameworks = [TestBundle.framework("Kit", imports: ["_mach_absolute_time"])]
    app.resourceManifests = [("Hello.app/Kit_Privacy.bundle/PrivacyInfo.xcprivacy", FakeApp.privacy(["NSPrivacyAccessedAPICategorySystemBootTime"]))]
    #expect(check(app).findings.isEmpty)
    var none = TestBundle(); none.frameworks = [TestBundle.framework("Kit", imports: ["_mach_absolute_time"])]
    #expect(check(none).findings.map(\.path) == ["Hello.app/Frameworks/Kit.framework/Kit"])
    var noReason = TestBundle(); noReason.imports = ["_mach_absolute_time"]
    noReason.privacy = ["NSPrivacyAccessedAPITypes": [["NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategorySystemBootTime", "NSPrivacyAccessedAPITypeReasons": [String]()]]]
    #expect(rules(check(noReason)) == ["privacy-manifest"])
}

@Test func anEmptyPurposeStringIsAnError() {
    var b = TestBundle(); b.info["NSCameraUsageDescription"] = "  "
    #expect(check(b).findings.map(\.severity) == [.error])
    b.info["NSCameraUsageDescription"] = "$(PRODUCT_NAME) uses the camera"
    #expect(check(b).findings.map(\.severity) == [.error])
}

@Test func signingIsNotCheckedOnAnUnsignedBuild() {
    var b = TestBundle(); b.signed = false
    let r = check(b)
    #expect(r.findings.isEmpty)
    #expect(r.notChecked.contains { $0.what.contains("not signed") })
    var dev = TestBundle(); dev.developmentProfile = true
    #expect(rules(check(dev)) == ["development-signing"])
    var push = TestBundle(); push.entitlements?["aps-environment"] = "development"
    #expect(rules(check(push)) == ["development-signing"])
    var sim = TestBundle(); sim.simulator = true
    #expect(rules(check(sim)) == ["sdk-version"])
}

@Test func theSDKRequirementFollowsTheDate() {
    var b = TestBundle(); b.sdk = "18.0"
    #expect(rules(check(b, today: ISO8601DateFormatter().date(from: "2026-01-10T00:00:00Z")!)) == [])
    #expect(rules(check(b, today: ISO8601DateFormatter().date(from: "2026-05-01T00:00:00Z")!)) == ["sdk-version"])
}

@Test func ignoredFindingsAreListedWithTheirReason() {
    var b = TestBundle(); b.urls.append(("Hello.app/Hello", "https://staging.api.example.com/v1"))
    let r = check(b, ignore: ["debug-host": "the staging server is only in the debug menu", "no-such-rule": "x"])
    #expect(r.findings.map(\.rule) == ["unknown-ignore"])
    #expect(r.ignored.map(\.finding.rule) == ["debug-host"] && r.ignored.first?.reason == "the staging server is only in the debug menu")
    #expect(r.text.contains("ignored: debug-host"))
}

@Test func nothingReadIsNeverReportedAsPassing() {
    let r = check(nil, nil)
    #expect(r.verdict == .notChecked)
    #expect(r.text.contains("NOT CHECKED"))
    #expect(r.notChecked.contains { $0.cites == "4.2, 4.3" })
}

@Test func oldRulesSaySo() {
    let later = ReviewRules.written.addingTimeInterval(200 * 86400)
    #expect(check(today: later).stale)
    #expect(check(today: later).text.contains("rules are 200 days old"))
    #expect(!check().stale)
}

@Test func theReportAsJSON() throws {
    var b = TestBundle(); b.info["ITSAppUsesNonExemptEncryption"] = nil
    let json = try JSONSerialization.jsonObject(with: try check(b).json()) as? [String: Any]
    #expect(json?["verdict"] as? String == "clear")
    #expect((json?["findings"] as? [[String: Any]])?.first?["rule"] as? String == "encryption-key")
    #expect((json?["rules"] as? [String: Any])?["written"] as? String == "2026-12-03")
}
