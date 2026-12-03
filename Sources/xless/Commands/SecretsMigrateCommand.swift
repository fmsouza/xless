import ArgumentParser
import Foundation
import XlessCore
import XlessVault

struct SecretsMigrateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "migrate",
        abstract: "Copy or move the secrets to another backend (the vault, a credential helper, the system's keychain), in memory only.",
        discussion: """
        A backend is vault, helper:<name>, keychain (keychain:<file> for a keychain file), windows or secret-service \
        (secret-service:<collection>); --from is config.yml's secrets.backend by default. Each entry goes from one to the \
        other inside this process, never through a file, an argument or the environment, with its kind and every ID and \
        date; the source is unlocked once, the target once, and the target is test-written first.

        Every entry is then read back from the target and compared; only after that, with --move, is it removed from the \
        source. An entry the target has already is left as it is, and named, unless it is the same: --replace overwrites \
        it. An interrupted migration resumes when the same command is run again. The saved Apple ID session stays in the \
        vault (no other backend takes one). Afterwards it offers to make the target secrets.backend in config.yml. \
        docs/secrets.md#moving-the-secrets-to-another-backend.
        """)

    @Argument(help: "The entries to migrate (default: every one).") var names: [String] = []
    @Option(help: ArgumentHelp("Where the secrets are: \(SecretsBackend.names) (default: secrets.backend in config.yml).", valueName: "backend"))
    var from: String?
    @Option(help: ArgumentHelp("Where they go: \(SecretsBackend.names).", valueName: "backend")) var to: String
    @Flag(help: "Remove each entry from the source once the target has it, read back and compared (default: copy, the source untouched).")
    var move = false
    @Flag(help: "Overwrite an entry the target has already when it is another one (default: leave it, and name it).") var replace = false
    @Flag(help: "List what would be copied, skipped and in conflict, from the names alone: no secret is read, nothing is asked.")
    var dryRun = false

    func run() throws {
        try SecretStoreCLI.run {
            let configured = try UserConfig.secretsBackend()
            let source = try from.map { try SecretsBackend.named($0, configured: configured) } ?? configured
            let target = try SecretsBackend.named(to, configured: configured)
            guard source != target else {
                throw VaultError(.invalidInput, "--from and --to name the same backend, \(target.name)", fix: "name another one: \(SecretsBackend.names)")
            }
            // Stores of their own: no offer to keep the source unlocked (it is locked afterwards), and either side may be
            // another than config.yml's.
            func open(_ backend: SecretsBackend) throws -> any SecretStore {
                try ConfiguredSecretStore.open(backend, cache: SecretStoreCLI.cache, manner: nil, prompter: { try? TerminalPrompter.forSecretStore() }).store
            }
            let from = try open(source), into = try open(target)
            defer {
                (from as? VaultSecretStore)?.forget()
                (into as? VaultSecretStore)?.forget()
            }
            let migration = SecretMigration(source: from, target: into)
            if dryRun {
                Self.show(try migration.plan(names: names), move: move, replace: replace, source: from, target: into)
                return
            }
            let result = Result { try migration.run(names: names, move: move, replace: replace) }
            Self.lockSource(from)
            let report = try result.get()
            Self.show(report, move: move, target: into)
            guard report.isComplete else {
                let left = report.outcomes.filter { !$0.outcome.isInTarget }.map(\.name) + report.keptInSource.map(\.name)
                throw VaultError(.invalidInput, "\(left.count) entr\(left.count == 1 ? "y was" : "ies were") not \(move ? "moved" : "copied"): \(left.joined(separator: ", "))",
                                 fix: "see why above; --replace overwrites an entry the target has; running the command again goes on where it stopped")
            }
            if target != configured { Self.offerBackend(target, place: into.place) }
        }
    }

    /// The source's unlock is not kept: the vault's held key is forgotten (as `xless secrets lock` does).
    static func lockSource(_ store: any SecretStore) {
        guard let vault = store as? VaultSecretStore, let file = (try? vault.vault.read()) ?? nil else { return }
        vault.forget()
        do {
            if try SecretStoreCLI.cache.forget(id: file.id) { print("locked \(vault.place) (the source)") }
        } catch { SecretStoreCLI.say("warning: \(vault.place) may still be unlocked: \(error)") }
    }

    static func show(_ plan: [SecretMigration.Planned], move: Bool, replace: Bool, source: any SecretStore, target: any SecretStore) {
        var copies = 0
        for item in plan {
            switch item.step {
            case .copy:
                copies += 1
                print("would \(move ? "move" : "copy") \(item.entry.name) (\(item.entry.kind.rawValue))")
            case .inTarget:
                copies += 1
                print("\(item.entry.name): \(target.place) has one already: left as it is unless it is the same\(replace ? ", else replaced (--replace)" : " (--replace overwrites it)")")
            case .skip(let why):
                print("\(item.entry.name): not migrated: \(why)\(item.entry.kind == .appleSession ? Self.signInAgain : "")")
            }
        }
        if plan.isEmpty { print("\(source.place) has no entry to migrate") }
        if move, copies > 0 { print("each would be removed from \(source.place) once read back from \(target.place)") }
        print("--dry-run: no secret was read, nothing was asked or written")
    }

    static let signInAgain = "; it stays where it is: sign in again with `xless auth login` once the other backend is in use"

    static func show(_ report: SecretMigration.Report, move: Bool, target: any SecretStore) {
        for (name, outcome) in report.outcomes {
            switch outcome {
            case .copied: print("copied \(name) to \(target.place)")
            case .replaced: print("replaced \(name) in \(target.place) (it had another one)")
            case .same: print("\(name): \(target.place) has the same already")
            case .conflict: print("\(name): \(target.place) has another one (another kind, ID or value): left as it is in both (--replace overwrites it)")
            case .cannotKeep(let why), .notVerified(let why): print("\(name): left in the source: \(why)")
            }
        }
        for (name, why) in report.skipped {
            print("\(name): not migrated: \(why)\(name == SecretEnvironment.savedSession ? Self.signInAgain : "")")
        }
        if !report.removed.isEmpty { print("removed from the source, once read back from \(target.place): \(report.removed.joined(separator: ", "))") }
        for (name, why) in report.keptInSource { print("\(name): left in the source: \(why)") }
        let there = report.outcomes.filter(\.outcome.isInTarget).count
        if !report.outcomes.isEmpty {
            print("\(there) of \(report.outcomes.count) entr\(report.outcomes.count == 1 ? "y is" : "ies are") in \(target.place), each read back and compared\(move ? "" : "; the source is untouched")")
        } else if report.skipped.isEmpty {
            print("nothing to migrate")
        }
    }

    /// Offers (on a terminal, input allowed) to make `backend` config.yml's secrets.backend; otherwise says how.
    static func offerBackend(_ backend: SecretsBackend, place: String) {
        let file = UserConfig.file().path
        do {
            if !InputGate.isOff, let terminal = try? TerminalPrompter.forSecretStore(),
               try terminal.confirm("Keep the secrets in \(place) from now on (\(backend.configLine) in \(file))?") {
                try UserConfig.setSecretsBackend(backend)
                print("set \(backend.configLine) in \(file): xless now uses \(place)")
                return
            }
        } catch {
            SecretStoreCLI.say("warning: config.yml was not changed: \(error)")
        }
        print("to use \(place) from now on, set \(backend.configLine) in \(file)")
    }
}
