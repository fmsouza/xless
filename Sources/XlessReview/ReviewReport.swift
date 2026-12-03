import Foundation
import XlessASC

/// Something a rule found.
public struct ReviewFinding: Sendable, Equatable, Encodable {
    /// error: App Review (or App Store Connect) is likely to send the app back; warning: a risk; note: worth knowing.
    public enum Severity: String, Sendable, Encodable { case error, warning, note }

    public var rule: String
    public var severity: Severity
    /// The guideline or upload error the rule comes from.
    public var cites: String
    /// The file, key or binary it is about.
    public var path: String
    public var message: String
    public var fix: String

    public init(rule: String, severity: Severity, cites: String, path: String, message: String, fix: String) {
        self.rule = rule; self.severity = severity; self.cites = cites; self.path = path; self.message = message; self.fix = fix
    }

    /// A finding of a rule of the catalog, with its severity unless another is given.
    init(_ rule: String, _ path: String, _ message: String, fix: String, severity: Severity? = nil) {
        let r = ReviewRules.rule(rule)
        self.init(rule: rule, severity: severity ?? r?.severity ?? .warning, cites: r?.cites ?? "xless", path: path, message: message, fix: fix)
    }

    /// `error: privacy-manifest [ITMS-91053, 5.1.1] Hello.app/Hello: … — fix`
    public var line: String { "\(severity.rawValue): \(rule) [\(cites)] \(path): \(message) — \(fix)" }
}

/// What `xless release check` found, and what it did not look at.
public struct ReviewReport: Sendable, Encodable {
    public enum Verdict: String, Sendable, Encodable {
        /// An error: App Review is likely to send the app back.
        case blocked
        /// No error (warnings and notes may remain).
        case clear
        /// Neither a build nor a listing was read: nothing was checked.
        case notChecked
    }

    public struct Ignored: Sendable, Encodable {
        public var finding: ReviewFinding
        public var reason: String
    }

    public var findings: [ReviewFinding]
    public var ignored: [Ignored]
    /// What App Review looks at that was not checked: by a rule that had nothing to read, or left to a person.
    public var notChecked: [ReviewNotChecked]
    /// What was read: the build, the listing, App Store Connect.
    public var checked: [String]
    public var stale: Bool
    public var age: Int

    public var errors: Int { findings.filter { $0.severity == .error }.count }
    public var warnings: Int { findings.filter { $0.severity == .warning }.count }
    public var verdict: Verdict { errors > 0 ? .blocked : checked.isEmpty ? .notChecked : .clear }

    /// Findings by severity (errors first), then what was ignored, what was not checked, and the verdict.
    public var text: String {
        var out = ""
        for severity in [ReviewFinding.Severity.error, .warning, .note] {
            for f in findings where f.severity == severity { out += f.line + "\n" }
        }
        for i in ignored { out += "ignored: \(i.finding.rule) [\(i.finding.cites)] \(i.finding.path): \(i.finding.message) (reviewCheck.ignore: \(i.reason))\n" }
        if !notChecked.isEmpty {
            out += "not checked, for a person to look at:\n"
            for n in notChecked { out += "  [\(n.cites)] \(n.what)\n" }
        }
        if stale {
            out += "note: these rules are \(age) days old (\(ReviewRules.writtenText)); Apple's guidelines may have changed since: update xless\n"
        }
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        let read = checked.isEmpty ? "nothing was read" : "checked \(checked.joined(separator: ", "))"
        switch verdict {
        case .blocked:
            out += "release check: BLOCKED — \(plural(errors, "likely rejection")), \(plural(warnings, "risk")); \(read) (rules of \(ReviewRules.writtenText))\n"
        case .clear:
            out += "release check: CLEAR — no likely rejection found, \(plural(warnings, "risk")); \(read) (rules of \(ReviewRules.writtenText))\n"
        case .notChecked:
            out += "release check: NOT CHECKED — \(read): give --build or run it next to a build and an appstore/ directory\n"
        }
        return out
    }

    enum Keys: String, CodingKey { case verdict, rules, checked, findings, ignored, notChecked }
    enum RuleKeys: String, CodingKey { case written, guidelines, stale }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(verdict, forKey: .verdict)
        var rules = c.nestedContainer(keyedBy: RuleKeys.self, forKey: .rules)
        try rules.encode(ReviewRules.writtenText, forKey: .written)
        try rules.encode(ReviewRules.guidelines, forKey: .guidelines)
        try rules.encode(stale, forKey: .stale)
        try c.encode(checked, forKey: .checked)
        try c.encode(findings, forKey: .findings)
        try c.encode(ignored, forKey: .ignored)
        try c.encode(notChecked, forKey: .notChecked)
    }

    /// The `--json` document.
    public func json() throws -> Data { Data(try ASCOutput.json(self).utf8) }
}
