import Foundation
import XlessCore

/// An entry with its value, in this process's memory only (never a file, an argument or the environment). Whoever made
/// it wipes `secret` once done.
public struct SecretRecord: Sendable {
    public let name: String
    public let kind: VaultEntry.Kind
    public let metadata: VaultEntry.Metadata
    public let secret: SecretBytes

    public init(name: String, kind: VaultEntry.Kind, metadata: VaultEntry.Metadata, secret: SecretBytes) {
        self.name = name
        self.kind = kind
        self.metadata = metadata
        self.secret = secret
    }

    public init(_ entry: VaultEntry, secret: SecretBytes) {
        self.init(name: entry.name, kind: entry.kind, metadata: entry.metadata, secret: secret)
    }
}

/// Writing whole entries into a store and checking that it has them: what `xless secrets migrate` (`SecretMigration`)
/// does for the target, and what a restore does with a backup's entries.
///
/// The rules: an entry the target cannot keep (`SecretStore.cannotKeep`) is left out; one the target has already is left
/// as it is unless it is the same (kind, every field, value), or `replace` is set; everything is written in one
/// `SecretStore.update` (which re-checks the names under the store's own lock); then the target is listed afresh and every
/// entry that should be there is read back and compared, value and fields. Only an entry that passed (`isInTarget`) may be
/// removed from wherever it came from.
public enum SecretTransfer {
    public enum Outcome: Equatable, Sendable {
        /// Written; it was not there.
        case copied
        /// Written over another entry of that name (`replace`).
        case replaced
        /// The target had the same entry already: nothing written.
        case same
        /// The target has another entry of that name (another kind, field or value), left as it is.
        case conflict
        /// The target cannot keep it (why): nothing written.
        case cannotKeep(String)
        /// Written (or there), but it did not read back as it should (why).
        case notVerified(String)

        /// Whether the target has it, read back and compared.
        public var isInTarget: Bool {
            switch self {
            case .copied, .replaced, .same: true
            case .conflict, .cannotKeep, .notVerified: false
            }
        }
    }

    /// Whether `entry` is of `kind` with `metadata`: every field this xless knows (and dates to the second, as every store
    /// keeps them).
    public static func sameEntry(_ entry: VaultEntry, kind: VaultEntry.Kind, metadata: VaultEntry.Metadata) -> Bool {
        entry.kind == kind && HelperLabel(kind: entry.kind, metadata: entry.metadata) == HelperLabel(kind: kind, metadata: metadata)
    }

    /// Writes `records` into `target` by the rules above. The caller has unlocked it, checked that it may be changed
    /// (`SecretCatalog.requireWritable`) and that it keeps what it is given (`SecretStore.probeWrites`).
    /// - Returns: each record's outcome, in the order of `records`.
    /// - Throws: when the target cannot be read or written; what was written before stays (running again finds it the same).
    public static func copy(_ records: [SecretRecord], into target: any SecretStore, replace: Bool, reason: String) throws -> [Outcome] {
        let catalog = try target.existingCatalog()
        var outcomes: [Outcome] = []
        var changes: [SecretChange] = []
        for record in records {
            if let why = target.cannotKeep(record.kind, secret: record.secret) {
                outcomes.append(.cannotKeep(why))
                continue
            }
            guard let there = catalog.entry(named: record.name) else {
                changes.append(.add(name: record.name, kind: record.kind, metadata: record.metadata, secret: record.secret))
                outcomes.append(.copied)
                continue
            }
            let theirs = try target.secret(there, in: catalog, reason: reason)
            defer { theirs.wipe() }
            if sameEntry(there, kind: record.kind, metadata: record.metadata), theirs == record.secret {
                outcomes.append(.same)
            } else if replace {
                changes.append(.replace(name: record.name, kind: record.kind, metadata: record.metadata, secret: record.secret))
                outcomes.append(.replaced)
            } else {
                outcomes.append(.conflict)
            }
        }
        if !changes.isEmpty {
            try target.update(reason: reason) { current in
                let changed = VaultError(.io, "\(target.place) changed while the secrets were being written to it", fix: "run the same command again")
                guard current.id == catalog.id else { throw changed }
                for change in changes {
                    switch change {
                    case .add(let name, _, _, _): if current.entry(named: name) != nil { throw changed }
                    case .replace(let name, _, _, _): if current.entry(named: name) == nil { throw changed }
                    case .remove: break
                    }
                }
                return changes
            }
        }
        let fresh = try target.existingCatalog()
        for (index, record) in records.enumerated() where outcomes[index].isInTarget {
            guard let back = fresh.entry(named: record.name) else {
                outcomes[index] = .notVerified("\(target.place) does not list it after it was written")
                continue
            }
            guard sameEntry(back, kind: record.kind, metadata: record.metadata) else {
                outcomes[index] = .notVerified("its kind or IDs read back from \(target.place) are not what was written")
                continue
            }
            let value = try target.secret(back, in: fresh, reason: reason)
            defer { value.wipe() }
            if value != record.secret { outcomes[index] = .notVerified("its value read back from \(target.place) is not what was written") }
        }
        return outcomes
    }
}

/// `xless secrets migrate`: entries copied from one store to another, and with `move` removed from the first once the second
/// has them, read back and compared. In memory only; each store is unlocked once.
///
/// Safe to stop at any point and run again: nothing is removed from the source before the target has it, read back, and
/// the source still holds what was copied (re-read under its writers' lock); an entry copied before an interruption is
/// found the same in the target and only removed then.
public final class SecretMigration {
    public let source: any SecretStore
    public let target: any SecretStore

    public init(source: any SecretStore, target: any SecretStore) {
        self.source = source
        self.target = target
    }

    public enum Step: Equatable, Sendable {
        /// The target has no entry of that name.
        case copy
        /// The target has one: the same (nothing to do), or another (a conflict), which only the values tell.
        case inTarget
        /// Not migrated (why).
        case skip(String)
    }

    public struct Planned: Sendable {
        public let entry: VaultEntry
        public let step: Step
    }

    public struct Report: CustomStringConvertible, Sendable {
        /// Each entry migrated or tried, in the source's order.
        public var outcomes: [(name: String, outcome: SecretTransfer.Outcome)] = []
        /// What was not tried (why): the saved Apple ID session where the target takes none, a test write's leftover.
        public var skipped: [(name: String, why: String)] = []
        /// With `move`: what was removed from the source.
        public var removed: [String] = []
        /// With `move`: what the target has but was left in the source (why).
        public var keptInSource: [(name: String, why: String)] = []

        public func outcome(of name: String) -> SecretTransfer.Outcome? { outcomes.first { $0.name == name }?.outcome }

        /// Every entry tried is in the target (and, with `move`, out of the source).
        public var isComplete: Bool { outcomes.allSatisfy(\.outcome.isInTarget) && keptInSource.isEmpty }

        public var description: String {
            (outcomes.map { "\($0.name): \($0.outcome)" } + skipped.map { "\($0.name): skipped (\($0.why))" }
                + removed.map { "\($0): removed" } + keptInSource.map { "\($0.name): kept (\($0.why))" }).joined(separator: "; ")
        }
    }

    /// The names of throwaway entries xless writes to test a store (a leftover is never migrated).
    static let aliasPrefix = "xless-migrate-probe."
    static let testPrefixes = [NativeSecretStore.probePrefix, HelperSecretStore.probePrefix, aliasPrefix]

    /// What `run` would do, from the names alone: nothing is unlocked, no value read, nothing asked.
    /// - Parameter names: the entries (each must be in the source); empty: every one.
    public func plan(names: [String]) throws -> [Planned] {
        try plan(names, source: try source.existingCatalog(), target: try target.existingCatalog())
    }

    private func plan(_ names: [String], source sourceCatalog: SecretCatalog, target targetCatalog: SecretCatalog) throws -> [Planned] {
        var entries = sourceCatalog.entries
        if !names.isEmpty {
            if let missing = names.first(where: { sourceCatalog.entry(named: $0) == nil }) {
                throw VaultError(.noEntry, "\(source.place) has no entry \(missing); nothing was migrated",
                                 fix: "see what it has with `xless secrets migrate --dry-run` (and the same --from)")
            }
            entries = entries.filter { names.contains($0.name) }
        }
        return entries.map { entry in
            if Self.testPrefixes.contains(where: { entry.name.hasPrefix($0) }) {
                return Planned(entry: entry, step: .skip("a test entry an earlier xless command left behind (remove it with `xless secrets rm \(entry.name)`)"))
            }
            if let why = target.cannotKeep(entry.kind, secret: nil) { return Planned(entry: entry, step: .skip(why)) }
            return Planned(entry: entry, step: targetCatalog.entry(named: entry.name) == nil ? .copy : .inTarget)
        }
    }

    /// Copies (with `move`: moves) `names` (empty: every entry) from the source to the target.
    ///
    /// In this order: both stores listed (nothing asked); unknown names refused; the target unlocked and test-written
    /// (`probeWrites`), and with `move` checked to be another store than the source; the source unlocked and every entry
    /// read; `SecretTransfer.copy`; with `move`, one update of the source that removes each entry the target has, read back,
    /// if the source still holds it as it was read.
    public func run(names: [String], move: Bool, replace: Bool) throws -> Report {
        let reason = "\(move ? "moving" : "copying") secrets to \(target.place)"
        let sourceCatalog = try source.existingCatalog()
        let targetCatalog = try target.existingCatalog()
        let planned = try plan(names, source: sourceCatalog, target: targetCatalog)
        var report = Report()
        var selected: [VaultEntry] = []
        for item in planned {
            if case .skip(let why) = item.step { report.skipped.append((item.entry.name, why)) } else { selected.append(item.entry) }
        }
        guard !selected.isEmpty else { return report }
        try targetCatalog.requireWritable()
        if move { try sourceCatalog.requireWritable() }
        try target.unlock(targetCatalog, remember: nil, reason: reason)
        try target.probeWrites(reason: reason)
        if move { try requireTwoStores(reason: reason) }
        try source.unlock(sourceCatalog, remember: nil, reason: reason)

        var records: [SecretRecord] = []
        defer { for record in records { record.secret.wipe() } }
        for entry in selected { records.append(SecretRecord(entry, secret: try source.secret(entry, in: sourceCatalog, reason: reason))) }
        let outcomes = try SecretTransfer.copy(records, into: target, replace: replace, reason: reason)
        report.outcomes = zip(records, outcomes).map { ($0.name, $1) }

        let verified = zip(records, outcomes).filter { $0.1.isInTarget }.map(\.0)
        guard move, !verified.isEmpty else { return report }
        var removed: [String] = [], kept: [(name: String, why: String)] = []
        try source.update(reason: reason) { current in
            removed = []
            kept = []
            guard current.id == sourceCatalog.id else {
                throw VaultError(.io, "\(source.place) was replaced while the secrets were being moved; nothing was removed from it", fix: "run the same command again")
            }
            var changes: [SecretChange] = []
            for record in verified {
                guard let now = current.entry(named: record.name) else { continue } // gone already
                let changed = "it changed in \(source.place) while it was being moved"
                guard SecretTransfer.sameEntry(now, kind: record.kind, metadata: record.metadata) else {
                    kept.append((record.name, changed))
                    continue
                }
                let value = try source.secret(now, in: current, reason: reason)
                defer { value.wipe() }
                guard value == record.secret else {
                    kept.append((record.name, changed))
                    continue
                }
                changes.append(.remove(name: record.name))
                removed.append(record.name)
            }
            return changes
        }
        report.removed = removed
        report.keptInSource = kept
        return report
    }

    /// Refuses, before a move, two names of one store (`helper:secret-tool` and `secret-service` keep the same items, two
    /// helpers may wrap one keyring): removing from the source would remove the only copy. A throwaway entry is written to
    /// the target, looked for in the source, and removed. The vault's file is its own: nothing to check when it is one side.
    private func requireTwoStores(reason: String) throws {
        if source is VaultSecretStore || target is VaultSecretStore { return }
        let name = Self.aliasPrefix + HelperSecretStore.randomHex(8) + "@XLESSPROBE"
        let value = SecretBytes(utf8: HelperSecretStore.randomHex(32))
        defer { value.wipe() }
        try target.update(reason: reason) { _ in [.add(name: name, kind: .generic, metadata: VaultEntry.Metadata(), secret: value)] }
        var shared = false
        let looked = Result { try source.update(reason: reason) { current in
            shared = current.entry(named: name) != nil
            return []
        } }
        let removal = Result { try target.update(reason: reason) { _ in [.remove(name: name)] } }
        try looked.get()
        if shared {
            throw VaultError(.invalidInput, "\(source.place) and \(target.place) are the same store (an entry written to the second is listed by the first): moving would remove the only copy of each secret; nothing was moved",
                             fix: "nothing to move: set secrets.backend in \(UserConfig.file().path) to the one you want to use")
        }
        do { try removal.get() } catch let e as VaultError {
            throw VaultError(e.kind, "\(e.cause); \(target.place) may still hold the test entry \(name)", fix: "\(e.fix); then remove it with `xless secrets rm \(name)`")
        }
    }
}
