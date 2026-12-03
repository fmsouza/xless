import Foundation
import XlessCore
import XlessStore

/// Where `xless release check` (and `release submit`'s pre-flight) finds what it reads: the build given, else the one the
/// project's last build left; the `appstore/` directory; the exceptions of app.yml and of the command line.
public struct ReviewSources: Sendable {
    /// `--build`; nil: the project's last build (`defaultBuild`).
    public var build: URL?
    /// The directory whose `.xless/build/<platform>/` holds the project's builds.
    public var project: URL
    /// App Store Connect's platform: IOS, MAC_OS…
    public var platform: String
    /// The `appstore/` directory; nil or missing: no listing.
    public var manifestDir: URL?
    /// Rule → reason, from the command line (`--ignore`); app.yml's are added.
    public var ignore: [String: String] = [:]

    public init(build: URL? = nil, project: URL, platform: String, manifestDir: URL?) {
        self.build = build; self.project = project; self.platform = platform; self.manifestDir = manifestDir
    }

    /// The signed `.app` in `.xless/build/<platform>/signed/`, else the `.ipa` in `out/`; nil with why when there is
    /// none, or more than one.
    public static func defaultBuild(project: URL, platform: String) -> (url: URL?, note: String) {
        guard let p = Platform.allCases.first(where: { $0.ascPlatform == platform }) else {
            return (nil, "xless builds no \(platform) app to look for: give --build <.app or .ipa>")
        }
        let paths = StagePaths(project: project, platform: p)
        func only(_ dir: URL, _ ext: String) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().filter { $0.hasSuffix(".\(ext)") }.map { dir.appendingPathComponent($0) }
        }
        let shown = { (u: URL) in u.path.hasPrefix(project.path + "/") ? String(u.path.dropFirst(project.path.count + 1)) : u.path }
        for (dir, ext) in [(paths.signed, "app"), (paths.out, "ipa")] {
            let found = only(dir, ext)
            if found.count == 1 { return (found[0], "") }
            if found.count > 1 { return (nil, "\(shown(dir)) holds \(found.count) .\(ext) bundles: give --build <path>") }
        }
        return (nil, "no build in \(shown(paths.signed)) or \(shown(paths.out)): give --build <.app or .ipa>, or build it (`xless run`)")
    }

    /// The listing, when its directory exists.
    func manifest() -> StoreManifest? {
        guard let dir = manifestDir, FileManager.default.fileExists(atPath: dir.path) else { return nil }
        return ManifestReader.read(dir).manifest
    }

    /// Everything read. A build given (`build`) that cannot be read is an error; the default one is a note.
    public func input(today: Date = Date()) throws -> ReviewInput {
        let manifest = manifest()
        var ignore: [String: String] = [:]
        for i in manifest?.app.reviewCheck?.ignore ?? [] {
            if let rule = i.rule?.trimmingCharacters(in: .whitespaces), !rule.isEmpty, let reason = i.reason, !reason.isEmpty { ignore[rule] = reason }
        }
        ignore.merge(self.ignore) { _, cli in cli }
        var input = ReviewInput(manifest: manifest, manifestName: manifestDir?.lastPathComponent ?? "appstore", ignore: ignore, today: today)
        if let build {
            do { input.bundle = try ReviewBundle.read(build) } catch {
                throw XlessError(.account, "the build \(build.path) cannot be checked: \(error)", fix: "give an .app directory or an .ipa (`--build`)")
            }
        } else {
            let found = Self.defaultBuild(project: project, platform: platform)
            if let url = found.url {
                do { input.bundle = try ReviewBundle.read(url) } catch { input.buildNote = "\(url.path) cannot be read: \(error)" }
            } else {
                input.buildNote = found.note
            }
        }
        return input
    }

    /// `release submit`'s pre-flight lines: the check's errors fail it, its warnings warn. The build's contents count
    /// only when the local build is the one submitted (`submitted`: its version and build number); the listing always.
    public func preflight(submitted: (version: String?, number: String)?, today: Date = Date()) -> [PreflightCheck] {
        let name = "review check"
        var input: ReviewInput
        do { input = try self.input(today: today) } catch {
            return [PreflightCheck(name, .warning, "\(error)", fix: "`xless release check --build <path>`")]
        }
        var checks: [PreflightCheck] = []
        if let b = input.bundle, let submitted {
            let local = "\(b.app.info["CFBundleShortVersionString"] as? String ?? "?")+\(b.app.info["CFBundleVersion"] as? String ?? "?")"
            let wanted = "\(submitted.version ?? "?")+\(submitted.number)"
            if b.app.info["CFBundleVersion"] as? String != submitted.number
                || (submitted.version != nil && b.app.info["CFBundleShortVersionString"] as? String != submitted.version) {
                input.bundle = nil
                input.buildNote = "the local build is \(local), not the submitted \(wanted)"
                checks.append(PreflightCheck(name, .skipped, "the local build (\(b.path)) is \(local), the submission's is \(wanted): its contents were not checked",
                                             fix: "`xless release check --build <the .ipa of \(wanted)>`"))
            }
        } else if input.bundle == nil, let note = input.buildNote {
            checks.append(PreflightCheck(name, .skipped, "the build's contents were not checked: \(note)"))
        }
        let report = ReviewCheck.run(input)
        for f in report.findings where f.severity != .note {
            checks.append(PreflightCheck(name, f.severity == .error ? .failed : .warning, "\(f.rule) [\(f.cites)] \(f.path): \(f.message)", fix: f.fix))
        }
        if report.errors == 0 {
            let ignored = report.ignored.isEmpty ? "" : ", \(report.ignored.count) ignored"
            checks.append(PreflightCheck(name, .ok, "no likely rejection found (\(report.warnings) warning\(report.warnings == 1 ? "" : "s")\(ignored)); `xless release check` lists what is left to a person"))
        }
        return checks
    }
}
