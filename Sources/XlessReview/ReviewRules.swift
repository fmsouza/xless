import Foundation

/// One rule of `xless release check`: what it looks for, and where in Apple's rules that comes from. Written from Apple's
/// App Review Guidelines and Apple's documentation (the upload errors App Store Connect sends, `ITMS-…`).
public struct ReviewRule: Sendable, Equatable {
    /// What the rule reads: the built app, the `appstore/` listing, both, or App Store Connect (`--online`).
    public enum Source: String, Sendable { case bundle, manifest, both, online }

    /// How findings and `reviewCheck.ignore` name it.
    public var id: String
    /// The guideline (`5.1.1`) or Apple's upload error (`ITMS-91053`) it comes from.
    public var cites: String
    public var severity: ReviewFinding.Severity
    public var source: Source
    public var summary: String
}

/// Something App Review looks at that no rule can decide: listed for a person, never reported as passing.
public struct ReviewNotChecked: Sendable, Equatable, Encodable {
    public var cites: String
    public var what: String
}

/// The rules and their data, dated: `xless release check` says when they are older than `staleAfterDays`.
public enum ReviewRules {
    /// When the rules were written, against the App Review Guidelines as Apple published them that day.
    public static let writtenText = "2026-12-03"
    public static let written: Date = ISO8601DateFormatter().date(from: writtenText + "T00:00:00Z")!
    public static let guidelines = "App Review Guidelines as of 2026-12-03"
    public static let staleAfterDays = 180

    public static let all: [ReviewRule] = [
        ReviewRule(id: "purpose-string-missing", cites: "ITMS-90683, 5.1.1", severity: .error, source: .bundle,
                   summary: "a framework or API that needs the user's permission is linked, and Info.plist has no purpose string for it"),
        ReviewRule(id: "purpose-string-vague", cites: "5.1.1(ii)", severity: .warning, source: .bundle,
                   summary: "a purpose string is empty, unexpanded or too short to say what the data is used for"),
        ReviewRule(id: "privacy-manifest", cites: "ITMS-91053, 5.1.1", severity: .error, source: .bundle,
                   summary: "a required-reason API is used and no privacy manifest declares its category with a reason"),
        ReviewRule(id: "uiwebview", cites: "ITMS-90809, 2.5.1", severity: .error, source: .bundle,
                   summary: "UIWebView, which App Store Connect no longer accepts, is referenced"),
        ReviewRule(id: "development-signing", cites: "2.1, distribution signing", severity: .error, source: .bundle,
                   summary: "the build is signed for development: get-task-allow, a development push environment, or a profile that lists devices"),
        ReviewRule(id: "sdk-version", cites: "ITMS-90725", severity: .error, source: .bundle,
                   summary: "the build is made with an SDK older than App Store Connect takes, or for a simulator"),
        ReviewRule(id: "arbitrary-loads", cites: "App Transport Security, 5.1.1", severity: .note, source: .bundle,
                   summary: "NSAllowsArbitraryLoads turns App Transport Security off: App Review may ask why"),
        ReviewRule(id: "encryption-key", cites: "export compliance", severity: .warning, source: .bundle,
                   summary: "Info.plist has no ITSAppUsesNonExemptEncryption, so every build waits for the export compliance answer"),
        ReviewRule(id: "debug-host", cites: "2.1", severity: .warning, source: .bundle,
                   summary: "a URL points at this machine, a private network, or a test or staging server App Review cannot reach"),
        ReviewRule(id: "ipv4-literal", cites: "2.5.5", severity: .warning, source: .bundle,
                   summary: "a URL names an IPv4 address, which fails on the IPv6-only network App Review tests on"),
        ReviewRule(id: "intel-only", cites: "Apple silicon", severity: .note, source: .bundle,
                   summary: "a macOS app with only an x86_64 executable runs under Rosetta on Apple silicon"),
        ReviewRule(id: "tracking-without-att", cites: "5.1.2(i)", severity: .warning, source: .bundle,
                   summary: "an advertising or attribution SDK is in the app, and it never asks for tracking permission"),
        ReviewRule(id: "login-without-siwa", cites: "4.8", severity: .warning, source: .bundle,
                   summary: "a third-party login SDK is in the app, and Sign in with Apple is not"),
        ReviewRule(id: "demo-account", cites: "2.1", severity: .warning, source: .both,
                   summary: "the app signs users in, and the listing gives App Review no demo account and no notes"),
        ReviewRule(id: "privacy-label", cites: "5.1.1, 5.1.2", severity: .warning, source: .both,
                   summary: "an analytics or tracking SDK is in the app, and App Privacy (app.yml's privacy) does not say so"),
        ReviewRule(id: "other-platforms", cites: "2.3.10", severity: .error, source: .manifest,
                   summary: "the listing names another platform or app store"),
        ReviewRule(id: "apple-trademarks", cites: "5.2.5", severity: .warning, source: .manifest,
                   summary: "the app's name, subtitle or keywords use an Apple trademark"),
        ReviewRule(id: "placeholder-text", cites: "2.1", severity: .error, source: .manifest,
                   summary: "the listing or the app's name holds placeholder text (lorem ipsum, TODO)"),
        ReviewRule(id: "subscription-terms", cites: "3.1.2(c)", severity: .warning, source: .manifest,
                   summary: "the app sells subscriptions, and the listing links no Terms of Use (EULA)"),
        ReviewRule(id: "url-unreachable", cites: "5.1.1(i), 1.5", severity: .error, source: .online,
                   summary: "the privacy policy or support URL does not answer"),
        ReviewRule(id: "build-state", cites: "2.1, export compliance", severity: .error, source: .online,
                   summary: "the build is not on App Store Connect, not processed, expired, or its export compliance is not answered"),
    ]

    public static func rule(_ id: String) -> ReviewRule? { all.first { $0.id == id } }

    /// What App Review checks that is left to a person.
    public static let notChecked: [ReviewNotChecked] = [
        .init(cites: "4.2, 4.3", what: "the app does enough on its own (not a thin web wrapper) and is not a copy of another"),
        .init(cites: "2.3.1, 2.3.3", what: "the listing and screenshots show what the app does, and every feature it names works"),
        .init(cites: "1.2", what: "user-generated content can be reported, blocked and filtered"),
        .init(cites: "5.1.1(v)", what: "an app that creates accounts lets users delete theirs inside the app"),
        .init(cites: "3.1.1", what: "digital goods and features are sold with in-app purchase, and purchases can be restored"),
        .init(cites: "5.1.2", what: "users consent before their data goes to a third party, an AI service included"),
        .init(cites: "2.3.6", what: "the age rating answers match the content"),
        .init(cites: "2.4.5(i), 2.5.1", what: "entitlements the app declares but does not use, and private APIs other than UIWebView"),
        .init(cites: "ITMS-90717", what: "the App Store icon has no transparency (it is inside Assets.car)"),
        .init(cites: "3.1", what: "the Paid Apps agreement is in effect for a paid app or in-app purchases (no API)"),
        .init(cites: "App Store Connect", what: "the social media and China App Compliance declarations (no API, #179)"),
        .init(cites: "2.1", what: "a CloudKit schema is deployed to production"),
    ]

    // MARK: Data

    /// Frameworks that need a purpose string in Info.plist: any one of `keys` will do.
    static let purposeFrameworks: [(framework: String, keys: [String], what: String)] = [
        ("Contacts", ["NSContactsUsageDescription"], "contacts"),
        ("EventKit", ["NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription", "NSCalendarsWriteOnlyAccessUsageDescription",
                      "NSRemindersUsageDescription", "NSRemindersFullAccessUsageDescription"], "calendars and reminders"),
        ("Photos", ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"], "the photo library"),
        ("CoreLocation", ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationUsageDescription",
                          "NSLocationAlwaysUsageDescription"], "location"),
        ("HealthKit", ["NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"], "health data"),
        ("CoreMotion", ["NSMotionUsageDescription"], "motion and fitness data"),
        ("CoreBluetooth", ["NSBluetoothAlwaysUsageDescription", "NSBluetoothPeripheralUsageDescription"], "Bluetooth"),
        ("AppTrackingTransparency", ["NSUserTrackingUsageDescription"], "tracking"),
        ("Speech", ["NSSpeechRecognitionUsageDescription"], "speech recognition"),
        ("HomeKit", ["NSHomeKitUsageDescription"], "HomeKit"),
        ("NearbyInteraction", ["NSNearbyInteractionUsageDescription", "NSNearbyInteractionAllowOnceUsageDescription"], "nearby devices"),
    ]

    /// Classes whose use needs a purpose string, by the symbol that references them.
    static let purposeSymbols: [(symbol: String, keys: [String], what: String)] = [
        ("_OBJC_CLASS_$_AVCaptureDevice", ["NSCameraUsageDescription"], "the camera"),
        ("_OBJC_CLASS_$_AVAudioRecorder", ["NSMicrophoneUsageDescription"], "the microphone"),
    ]

    /// Required-reason API categories and the symbols that use them (Apple's "Describing use of required reason API";
    /// methods such as `systemUptime` or `activeInputModes` leave no symbol of their own and are not seen).
    static let requiredReasons: [(category: String, what: String, symbols: Set<String>)] = [
        ("NSPrivacyAccessedAPICategoryFileTimestamp", "file timestamp",
         ["_stat", "_fstat", "_lstat", "_fstatat", "_getattrlist", "_fgetattrlist", "_getattrlistat", "_getattrlistbulk",
          "_NSFileCreationDate", "_NSFileModificationDate", "_NSURLContentModificationDateKey", "_NSURLCreationDateKey"]),
        ("NSPrivacyAccessedAPICategorySystemBootTime", "system boot time", ["_mach_absolute_time"]),
        ("NSPrivacyAccessedAPICategoryDiskSpace", "disk space",
         ["_statfs", "_statvfs", "_fstatfs", "_fstatvfs", "_NSFileSystemFreeSize", "_NSFileSystemSize", "_NSURLVolumeAvailableCapacityKey",
          "_NSURLVolumeAvailableCapacityForImportantUsageKey", "_NSURLVolumeAvailableCapacityForOpportunisticUsageKey", "_NSURLVolumeTotalCapacityKey"]),
        ("NSPrivacyAccessedAPICategoryUserDefaults", "user defaults",
         ["_OBJC_CLASS_$_NSUserDefaults", "_CFPreferencesCopyAppValue", "_CFPreferencesSetAppValue", "_CFPreferencesAppSynchronize"]),
    ]

    /// The oldest SDK App Store Connect takes, by platform, from a date on (Apple's "Upcoming requirements").
    static let minimumSDKs: [String: [(since: String, sdk: String, name: String)]] = [
        "IOS": [("2025-04-24", "18.0", "iOS 18"), ("2026-04-28", "26.0", "iOS 26")],
        "TV_OS": [("2025-04-24", "18.0", "tvOS 18"), ("2026-04-28", "26.0", "tvOS 26")],
        "VISION_OS": [("2025-04-24", "2.0", "visionOS 2"), ("2026-04-28", "26.0", "visionOS 26")],
        "WATCH_OS": [("2025-04-24", "11.0", "watchOS 11"), ("2026-04-28", "26.0", "watchOS 26")],
    ]

    /// A third-party SDK, known by its framework's name or an Objective-C class of its own.
    struct SDK {
        enum Kind { case tracking, analytics, login, account }
        var name: String
        var kind: Kind
        var frameworks: Set<String>
        var classes: Set<String>
    }

    static let sdks: [SDK] = [
        SDK(name: "Meta (Facebook) SDK", kind: .tracking, frameworks: ["FBSDKCoreKit", "FBAudienceNetwork", "FacebookCore"], classes: ["FBSDKAppEvents", "FBAdSettings"]),
        SDK(name: "Google Mobile Ads", kind: .tracking, frameworks: ["GoogleMobileAds"], classes: ["GADMobileAds"]),
        SDK(name: "AppsFlyer", kind: .tracking, frameworks: ["AppsFlyerLib"], classes: ["AppsFlyerLib"]),
        SDK(name: "Adjust", kind: .tracking, frameworks: ["AdjustSdk", "Adjust"], classes: ["ADJConfig"]),
        SDK(name: "Branch", kind: .tracking, frameworks: ["BranchSDK", "Branch"], classes: ["BNCServerInterface"]),
        SDK(name: "AppLovin", kind: .tracking, frameworks: ["AppLovinSDK"], classes: ["ALSdk"]),
        SDK(name: "Unity Ads", kind: .tracking, frameworks: ["UnityAds"], classes: ["UADSMetaData"]),
        SDK(name: "ironSource", kind: .tracking, frameworks: ["IronSource"], classes: ["ISConfigurations"]),
        SDK(name: "Kochava", kind: .tracking, frameworks: ["KochavaTracker", "KochavaNetworking"], classes: ["KVATracker"]),
        SDK(name: "Singular", kind: .tracking, frameworks: ["Singular"], classes: ["SingularConfig"]),
        SDK(name: "TikTok Business SDK", kind: .tracking, frameworks: ["TikTokBusinessSDK"], classes: ["TikTokBusiness"]),
        SDK(name: "Firebase Analytics", kind: .analytics, frameworks: ["FirebaseAnalytics"], classes: ["FIRAnalytics"]),
        SDK(name: "Firebase Crashlytics", kind: .analytics, frameworks: ["FirebaseCrashlytics"], classes: ["FIRCrashlytics"]),
        SDK(name: "Sentry", kind: .analytics, frameworks: ["Sentry"], classes: ["SentrySDK"]),
        SDK(name: "Amplitude", kind: .analytics, frameworks: ["Amplitude", "AmplitudeSwift"], classes: ["Amplitude"]),
        SDK(name: "Mixpanel", kind: .analytics, frameworks: ["Mixpanel"], classes: ["Mixpanel"]),
        SDK(name: "Segment", kind: .analytics, frameworks: ["Segment"], classes: ["SEGAnalytics"]),
        SDK(name: "Bugsnag", kind: .analytics, frameworks: ["Bugsnag"], classes: ["Bugsnag"]),
        SDK(name: "Facebook Login", kind: .login, frameworks: ["FBSDKLoginKit", "FacebookLogin"], classes: ["FBSDKLoginManager"]),
        SDK(name: "Google Sign-In", kind: .login, frameworks: ["GoogleSignIn"], classes: ["GIDSignIn"]),
        SDK(name: "LINE SDK", kind: .login, frameworks: ["LineSDK", "LineSDKObjC"], classes: ["LineSDKLoginManager"]),
        SDK(name: "Twitter Kit", kind: .login, frameworks: ["TwitterKit"], classes: ["TWTRTwitter"]),
        SDK(name: "Firebase Authentication", kind: .account, frameworks: ["FirebaseAuth"], classes: ["FIRAuth"]),
        SDK(name: "Auth0", kind: .account, frameworks: ["Auth0"], classes: []),
        SDK(name: "Amazon Cognito", kind: .account, frameworks: ["AWSCognitoIdentityProvider"], classes: ["AWSCognitoIdentityUserPool"]),
    ]

    /// Other platforms and stores (2.3.10), as whole words.
    static let otherPlatforms = ["Android", "Google Play", "Play Store", "Windows Phone", "BlackBerry", "Galaxy Store", "AppGallery",
                                 "Amazon Appstore", "F-Droid"]

    /// Apple trademarks an app's name, subtitle and keywords leave out (5.2.5), as whole words.
    static let appleTrademarks = ["iPhone", "iPad", "iPod", "Apple Watch", "AirPods", "iCloud", "Siri", "FaceTime", "iMessage", "App Store",
                                  "Apple", "Mac", "macOS", "iOS", "iPadOS", "watchOS", "tvOS", "visionOS", "Vision Pro"]
}
