import ArgumentParser
import Foundation
import XlessCore
import XlessVault

/// What `secrets backup` and `secrets restore` share.
enum SecretBackupCLI {
    /// The terminal for a backup's passphrase (never a pipe, a file, an argument or the environment).
    static func terminal(_ what: String) throws -> TerminalPrompter {
        try TerminalPrompter(stage: .config, what: what, need: "a backup's passphrase is read from a terminal, and there is none",
                             fix: "a backup always needs its passphrase typed: run the command in an interactive terminal, without --no-input")
    }

    /// A store `backend` names, of its own (no offer to keep it unlocked), whatever config.yml says.
    static func open(_ backend: SecretsBackend) throws -> any SecretStore {
        try ConfiguredSecretStore.open(backend, cache: SecretStoreCLI.cache, manner: nil, prompter: { try? TerminalPrompter.forSecretStore() }).store
    }

    static func read(_ path: String) throws -> SecretBackup { try SecretBackup.decode(try SecretBackupFile.read(path), path: path) }

    static func describe(_ backup: SecretBackup) -> String {
        let made = backup.made
        return "\(backup.place): made \(ISO8601DateFormatter().string(from: made.at)) by \(made.by) from \(made.from), \(made.entries) entr\(made.entries == 1 ? "y" : "ies")"
    }

    static func list(_ backup: SecretBackup) -> String {
        backup.entries.isEmpty ? "It holds no entry." : VaultReport.list(backup)
    }

    /// The entries past their recorded expiry, one line each; nothing when there is none.
    static func expired(_ backup: SecretBackup) {
        for entry in backup.expired() {
            print("\(entry.name): past its recorded expiry (\(VaultReport.day(entry.metadata.expires)))")
        }
    }

    static let keepsAlive = "a backup keeps alive every key Apple still accepts: keep it off this machine, and destroy the old ones once revoked or replaced (docs/security.md#backups)"
}

struct SecretsBackupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Write every entry (or those named) to one new encrypted file with a passphrase of its own; --check or --list reads one.",
        discussion: """
        --out <file> writes the backup: each entry's value byte for byte, with its name, kind, team, key ID, issuer ID, \
        certificate ID and type, role, services and dates, sealed as the vault seals it (AES-256-GCM, scrypt) under a new \
        passphrase asked twice, not the store's: a backup opens without this machine, its keychain or its account. The \
        file is new (never over another, never through a link), mode 0600. --from takes a backend as `secrets migrate` \
        does (default: config.yml's). The saved Apple ID session is left out.

        --check <file> asks the backup's passphrase, checks every seal and lists the entries (never a value); --list \
        <file> lists them without the passphrase, unchecked. `xless secrets restore` puts a backup back. \
        docs/secrets.md#backing-up-the-store.
        """)

    @Argument(help: "The entries to back up (default: every one).") var names: [String] = []
    @Option(help: ArgumentHelp("Write a new backup to this file (it must not exist).", valueName: "file")) var out: String?
    @Option(help: ArgumentHelp("Open this backup with its passphrase, check every seal and list its entries.", valueName: "file")) var check: String?
    @Option(help: ArgumentHelp("List this backup's entries without its passphrase (unchecked).", valueName: "file")) var list: String?
    @Option(help: ArgumentHelp("The backend to back up: \(SecretsBackend.names) (default: secrets.backend in config.yml).", valueName: "backend"))
    var from: String?

    func validate() throws {
        guard [out, check, list].compactMap({ $0 }).count == 1 else { throw ValidationError("give one of --out <file>, --check <file> or --list <file>") }
        if out == nil, !names.isEmpty || from != nil { throw ValidationError("entry names and --from go with --out") }
    }

    func run() throws {
        try SecretStoreCLI.run {
            if let list {
                let backup = try SecretBackupCLI.read(list)
                print(SecretBackupCLI.describe(backup))
                print(SecretBackupCLI.list(backup))
                SecretBackupCLI.expired(backup)
                print("--list: read without the passphrase, nothing checked (`xless secrets backup --check` checks every seal)")
            } else if let check {
                let backup = try SecretBackupCLI.read(check)
                let terminal = try SecretBackupCLI.terminal("the passphrase of \(backup.place)")
                let records = try backup.open(asking: terminal)
                for record in records { record.secret.wipe() }
                print(SecretBackupCLI.describe(backup))
                print(SecretBackupCLI.list(backup))
                SecretBackupCLI.expired(backup)
                print("checked: it opens with its passphrase, and every entry's seal and the list of entries are intact")
            } else if let out {
                try backUp(to: out)
            }
        }
    }

    private func backUp(to out: String) throws {
        // Everything that can be refused without asking, first.
        try InputGate.require("a new passphrase for the backup", fix: "a backup always needs its passphrase typed: run the command in an interactive terminal, without --no-input")
        if SecretBackupFile.exists(out) { throw SecretBackupFile.alreadyThere(out) }
        let configured = try UserConfig.secretsBackend()
        let source = try from.map { try SecretsBackend.named($0, configured: configured) } ?? configured
        let store = try SecretBackupCLI.open(source)
        defer { (store as? VaultSecretStore)?.forget() }
        let terminal = try SecretBackupCLI.terminal("a new passphrase for the backup")
        let outcome = try SecretBackups.backUp(store, names: names, from: source.name) {
            terminal.say("The backup gets a passphrase of its own (not the store's): it opens with that alone, and it cannot be recovered.")
            return try VaultUnlocker.newPassphrase(terminal, prompt: "New backup passphrase: ")
        }
        for (name, why) in outcome.skipped { print("\(name): not backed up: \(why)") }
        let data = try outcome.backup.encoded()
        try SecretBackupFile.create(out, data)
        guard try SecretBackupFile.read(out) == data else {
            throw VaultError(.io, "\(out) does not read back as it was written", fix: "delete it and back up again to another disk")
        }
        let count = outcome.backup.entries.count
        print("backed up \(count) entr\(count == 1 ? "y" : "ies") of \(store.place) to \(out) (\(SecretStoreCLI.yours); read back byte for byte)")
        SecretBackupCLI.expired(outcome.backup)
        SecretStoreCLI.say("note: \(SecretBackupCLI.keepsAlive)")
    }
}

struct SecretsRestoreCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore",
        abstract: "Put a backup's entries (or those named) back into the secret store, or into another backend with --to.",
        discussion: """
        Asks the backup's passphrase and checks the whole backup (every seal, the list of entries) before anything is \
        written; then copies each entry as `secrets migrate` does, and reads it back. An entry the target has already is \
        left as it is, and named, unless it is the same: --replace overwrites it. --dry-run says what would be done and \
        writes nothing. --to takes a backend as `secrets migrate` does (default: config.yml's). \
        docs/secrets.md#backing-up-the-store.
        """)

    @Argument(help: "The backup (a file `xless secrets backup --out` wrote).") var file: String
    @Argument(help: "The entries to restore (default: every one).") var names: [String] = []
    @Option(help: ArgumentHelp("Where to restore: \(SecretsBackend.names) (default: secrets.backend in config.yml).", valueName: "backend"))
    var to: String?
    @Flag(help: "Overwrite an entry the target has already when it is another one (default: leave it, and name it).") var replace = false
    @Flag(help: "Open and check the backup, then list what would be restored, skipped and in conflict: nothing is written, and the target is not unlocked.")
    var dryRun = false

    func run() throws {
        try SecretStoreCLI.run {
            try InputGate.require("the passphrase of the backup \(file)", fix: "a backup always needs its passphrase typed: run the command in an interactive terminal, without --no-input")
            let backup = try SecretBackupCLI.read(file)
            let configured = try UserConfig.secretsBackend()
            let target = try to.map { try SecretsBackend.named($0, configured: configured) } ?? configured
            let into = try SecretBackupCLI.open(target)
            defer { (into as? VaultSecretStore)?.forget() }
            let restore = SecretRestore(backup: backup, target: into)
            print(SecretBackupCLI.describe(backup))
            let terminal = try SecretBackupCLI.terminal("the passphrase of \(backup.place)")
            if dryRun {
                let plan = try restore.plan(names: names)
                let records = try backup.open(asking: terminal)
                for record in records { record.secret.wipe() }
                Self.show(plan, replace: replace, target: into)
                SecretBackupCLI.expired(backup)
                print("--dry-run: the backup opened and every seal checked; nothing was written, \(into.place) was not unlocked")
                return
            }
            let report = try restore.run(names: names, replace: replace, prompter: terminal)
            Self.show(report, target: into)
            SecretBackupCLI.expired(backup)
            if report.outcomes.contains(where: \.outcome.isInTarget) {
                SecretStoreCLI.say("note: a key revoked at Apple since \(ISO8601DateFormatter().string(from: backup.made.at)) is of no use, even restored: `xless auth api-key list`, `xless certs list` and `xless keys list` show what Apple still has")
                SecretStoreCLI.say("note: \(SecretBackupCLI.keepsAlive)")
            }
            guard report.isComplete else {
                let left = report.outcomes.filter { !$0.outcome.isInTarget }.map(\.name)
                throw VaultError(.invalidInput, "\(left.count) entr\(left.count == 1 ? "y was" : "ies were") not restored: \(left.joined(separator: ", "))",
                                 fix: "see why above; --replace overwrites an entry the target has")
            }
        }
    }

    static func show(_ plan: [SecretMigration.Planned], replace: Bool, target: any SecretStore) {
        for item in plan {
            switch item.step {
            case .copy: print("would restore \(item.entry.name) (\(item.entry.kind.rawValue))")
            case .inTarget:
                print("\(item.entry.name): \(target.place) has one already: left as it is unless it is the same\(replace ? ", else replaced (--replace)" : " (--replace overwrites it)")")
            case .skip(let why): print("\(item.entry.name): not restored: \(why)")
            }
        }
        if plan.isEmpty { print("the backup has no entry to restore") }
    }

    static func show(_ report: SecretMigration.Report, target: any SecretStore) {
        for (name, outcome) in report.outcomes {
            switch outcome {
            case .copied: print("restored \(name) to \(target.place)")
            case .replaced: print("replaced \(name) in \(target.place) (it had another one)")
            case .same: print("\(name): \(target.place) has the same already")
            case .conflict: print("\(name): \(target.place) has another one (another kind, ID or value): left as it is (--replace overwrites it)")
            case .cannotKeep(let why), .notVerified(let why): print("\(name): not restored: \(why)")
            }
        }
        for (name, why) in report.skipped { print("\(name): not restored: \(why)") }
        let there = report.outcomes.filter(\.outcome.isInTarget).count
        if !report.outcomes.isEmpty {
            print("\(there) of \(report.outcomes.count) entr\(report.outcomes.count == 1 ? "y is" : "ies are") in \(target.place), each read back and compared")
        } else if report.skipped.isEmpty {
            print("nothing to restore")
        }
    }
}
