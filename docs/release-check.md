# Check for likely App Review rejections

`xless release check` looks, before a submission, for what App Review (or App Store Connect, when the build arrives) is
likely to send back: in the built app, in its `appstore/` listing, and with `--online` on App Store Connect. It runs offline
by default, the same on Linux, macOS and Windows, and on any app xless builds: an Xcode project, React Native, Tauri, Cargo,
a Swift package. `xless release submit` runs it in its pre-flight ([release.md](release.md)).

```sh
xless release check                                        # the project's last build, and appstore/
xless release check --build .xless/build/ios/out/Hello.ipa # an .ipa or an .app directory
xless release check --online                               # also App Store Connect, and the listing's URLs
xless release check --json                                 # one document (below)
```

- **The build** is `--build <.app or .ipa>`, else the one the project's last `xless run` left: the signed `.app` in
  `.xless/build/<platform>/signed/`, else the `.ipa` in `.xless/build/<platform>/out/` (in the overlay's work copy with
  `--config`). The platform is `--platform`, else app.yml's, else iOS. A macOS installer package (`.pkg`) is not read: give
  the signed `.app`. Without a build, the listing alone is checked, and the build is listed as not checked.
- **The listing** is the `appstore/` directory (`--dir`, `--config`: as for `xless store`). Run `xless store validate` for
  what a submission needs in it; the check looks at what App Review rejects in its content.
- **A finding** is one line: its severity, its rule, the guideline or Apple upload error it comes from, the file, key or
  binary, what was found, and the fix:

  ```
  error: privacy-manifest [ITMS-91053, 5.1.1] Hello.app/Hello: uses user defaults APIs (_OBJC_CLASS_$_NSUserDefaults) and no privacy manifest declares NSPrivacyAccessedAPICategoryUserDefaults with a reason — add it to the app's PrivacyInfo.xcprivacy …
  ```

  `error` is a likely rejection (or a build App Store Connect refuses), `warning` a risk, `note` worth knowing. The last line
  is the verdict: **BLOCKED** (an error), **CLEAR** (no error), or **NOT CHECKED** (neither a build nor a listing was read).
- **Exit codes:** 0 no error, **21** an error (as `release submit`'s failed pre-flight), 20 the check could not run (a
  `--build` that cannot be read, App Store Connect unreachable).
- **Not checked** is never passing: what App Review judges and no rule can (the list below), and what a rule had nothing to
  read for, are listed under *not checked, for a person to look at*.

## Exceptions

A finding that does not apply to the app is kept out of the verdict with the reason, in app.yml (`store pull` keeps it):

```yaml
reviewCheck:
  ignore:
    - rule: debug-host
      reason: the staging URL is only in the debug menu, which release builds leave out
```

`--ignore <rule>` does the same for one run. Ignored findings are still printed, as `ignored:`, with the reason.
`xless store validate` refuses an exception without a rule or a reason.

## The rules

The rules are written from Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and
Apple's documentation, as of **2026-12-03**: a check run with rules more than 180 days older than the day says so (update
xless). Each rule has a test that trips it and one that does not (`Tests/XlessReviewTests`).

From the build (offline):

| Rule | Cites | Severity | What it finds |
|---|---|---|---|
| `purpose-string-missing` | ITMS-90683, 5.1.1 | error | Contacts, EventKit, Photos, CoreLocation, HealthKit, CoreMotion, CoreBluetooth, AppTrackingTransparency, Speech, HomeKit or NearbyInteraction linked, or the camera (AVCaptureDevice) or microphone (AVAudioRecorder) used, and Info.plist has no purpose string for it (an extension's own Info.plist for an extension) |
| `purpose-string-vague` | 5.1.1(ii) | error when empty or a `$(…)` never filled in, else warning | a purpose string under 20 characters, or one with TODO, placeholder… |
| `privacy-manifest` | ITMS-91053, 5.1.1 | error (warning for macOS) | a required-reason API (file timestamps, system boot time, disk space, user defaults: by the symbols the executable imports) used by the app or a framework, and no privacy manifest declares its category with a reason: the framework's own, the app's, or one in a resource bundle of the app |
| `uiwebview` | ITMS-90809, 2.5.1 | error | UIWebView referenced by the app or a framework |
| `development-signing` | 2.1, distribution signing | error | signed with `get-task-allow`, for the development push environment, or with a profile that lists devices; an unsigned build is listed as not checked |
| `sdk-version` | ITMS-90725 | error | built for a simulator, or with an SDK older than App Store Connect takes: the iOS, tvOS, visionOS and watchOS 26 SDKs since 2026-04-28 (18 / 2 / 11 since 2025-04-24) |
| `arbitrary-loads` | App Transport Security, 5.1.1 | note | `NSAllowsArbitraryLoads`: App Review may ask why |
| `encryption-key` | export compliance | warning | no `ITSAppUsesNonExemptEncryption` in Info.plist |
| `debug-host` | 2.1 | warning | an http(s) URL in Info.plist, the executable's strings or `main.jsbundle` that points at this machine, a private network, a `.local`/`.test`/`.internal` name, or a `staging.`/`dev.`/`qa.` server |
| `ipv4-literal` | 2.5.5 | warning | such a URL that names a public IPv4 address |
| `intel-only` | Apple silicon | note | a macOS app with only x86_64 code |
| `tracking-without-att` | 5.1.2(i) | warning | an advertising or attribution SDK (Meta, Google Mobile Ads, AppsFlyer, Adjust, Branch, AppLovin, Unity Ads, ironSource, Kochava, Singular, TikTok) and no `NSUserTrackingUsageDescription` |
| `login-without-siwa` | 4.8 | warning | Facebook Login, Google Sign-In, LINE or Twitter Kit, and no Sign in with Apple (its entitlement or `ASAuthorizationAppleIDProvider`) |

From the build and the listing:

| Rule | Cites | Severity | What it finds |
|---|---|---|---|
| `demo-account` | 2.1 | warning | the app signs users in (a login or account SDK, Sign in with Apple), and app.yml has no `review.demoAccount` with `required: true` and no `review.notes` |
| `privacy-label` | 5.1.1, 5.1.2 | warning | an analytics or tracking SDK in the app, and `privacy:` says `collectsData: false`; or a tracking SDK, and no data declared with `tracking: true` |

From the listing:

| Rule | Cites | Severity | What it finds |
|---|---|---|---|
| `other-platforms` | 2.3.10 | error | Android, Google Play, Play Store, Windows Phone, BlackBerry, Galaxy Store, AppGallery, Amazon Appstore or F-Droid in a text of any locale |
| `apple-trademarks` | 5.2.5 | warning | iPhone, iPad, Apple Watch, iCloud, Siri, App Store, Apple, Mac, iOS… in the name, subtitle or keywords |
| `placeholder-text` | 2.1 | error for lorem ipsum, warning for TODO, TBD, FIXME, placeholder | in a text of the listing, or the app's display name |
| `subscription-terms` | 3.1.2(c) | warning | subscriptions in `subscriptions/`, no custom `eula`, and no description that links the Terms of Use |

With `--online` (App Store Connect is asked first, with the API key, as every account command does; then the URLs are
opened):

| Rule | Cites | Severity | What it finds |
|---|---|---|---|
| `build-state` | 2.1, export compliance | error, warning while processing or not uploaded | the build (the bundle's identifier, version and build number) not on App Store Connect, still processing, invalid, expired, or its export compliance not answered |
| `url-unreachable` | 5.1.1(i), 1.5 | error | a privacy policy, privacy choices or support URL of the listing that answers 4xx or 5xx, or not at all |

## Left to a person

Listed as not checked by every run: whether the app does enough on its own and is no copy (4.2, 4.3); whether the listing and
screenshots show what the app does, and what they name works (2.3.1, 2.3.3); moderation of user-generated content (1.2);
deleting an account inside the app (5.1.1(v)); in-app purchase for digital goods, and restoring purchases (3.1.1); consent
before data goes to a third party, an AI service included (5.1.2); the age rating answers (2.3.6); entitlements declared and not
used, and private APIs other than UIWebView (2.4.5(i), 2.5.1); the App Store icon's transparency, which is inside `Assets.car`
(ITMS-90717); the Paid Apps agreement (no API); the social media and China App Compliance declarations (no API,
[#179](https://github.com/fmsouza/xless/issues/179)); a CloudKit schema deployed to production.

## In `release submit`

`xless release submit` runs the check in its pre-flight, offline, after App Store Connect has named the build: its errors
are failed pre-flight lines (`FAIL  review check`), so nothing is sent; its warnings are warnings; `--dry-run` shows them with
the rest. The listing is the one the pre-flight reads. The local build's contents count only when it is the build submitted
(the same version and build number); otherwise a line says the contents were not checked, and `xless release check --build
<that build's .ipa>` checks them. `--no-check` leaves the check out; app.yml's exceptions apply.

## JSON

`--json` prints one document:

```json
{"verdict": "blocked" | "clear" | "notChecked",
 "rules": {"written": "2026-12-03", "guidelines": "App Review Guidelines as of 2026-12-03", "stale": false},
 "checked": ["the build Hello.ipa:Payload/Hello.app", "the listing appstore/"],
 "findings": [{"rule", "severity": "error" | "warning" | "note", "cites", "path", "message", "fix"}],
 "ignored": [{"finding": {…}, "reason"}],
 "notChecked": [{"cites", "what"}]}
```
