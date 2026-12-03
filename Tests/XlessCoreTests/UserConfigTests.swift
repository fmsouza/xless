import Foundation
import Testing
@testable import XlessCore

private func config(_ text: String?) throws -> ([String: String], URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xless-userconfig-\(UUID().uuidString)")
    let env = ["XDG_CONFIG_HOME": dir.path, "HOME": dir.path]
    if let text {
        let file = UserConfig.file(env: env)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    return (env, dir)
}

@Test func theSecretsBackendIsTheVaultByDefault() throws {
    for text in [nil, "", "team: ABCDE12345\n", "secrets:\n  backend: vault\n"] {
        let (env, dir) = try config(text)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try UserConfig.secretsBackend(env: env) == .vault, "\(text ?? "no file")")
    }
}

@Test func aHelperBackendNamesItsHelper() throws {
    let (env, dir) = try config("secrets:\n  backend: helper\n  helper: secret-tool\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try UserConfig.secretsBackend(env: env) == .helper("secret-tool"))
    #expect(try UserConfig.load(env: env).team == nil)
}

@Test func aKeychainBackendIsTheLoginKeychainUnlessOneIsNamed() throws {
    let (env, dir) = try config("secrets:\n  backend: keychain\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try UserConfig.secretsBackend(env: env) == .keychain(nil))
    let (named, namedDir) = try config("secrets:\n  backend: keychain\n  keychain: /Users/me/Library/Keychains/xless.keychain-db\n")
    defer { try? FileManager.default.removeItem(at: namedDir) }
    #expect(try UserConfig.secretsBackend(env: named) == .keychain("/Users/me/Library/Keychains/xless.keychain-db"))
}

@Test func aWindowsBackendIsDPAPIWithCredentialManager() throws {
    let (env, dir) = try config("secrets:\n  backend: windows\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try UserConfig.secretsBackend(env: env) == .windows)
}

@Test func aSecretServiceBackendIsTheDefaultCollectionUnlessOneIsNamed() throws {
    let (env, dir) = try config("secrets:\n  backend: secret-service\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try UserConfig.secretsBackend(env: env) == .secretService(collection: nil, allowPlain: false))
    let (named, namedDir) = try config("secrets:\n  backend: secret-service\n  collection: Work keys\n  allow-plain: true\n")
    defer { try? FileManager.default.removeItem(at: namedDir) }
    #expect(try UserConfig.secretsBackend(env: named) == .secretService(collection: "Work keys", allowPlain: true))
}

@Test func aBadSecretsSettingIsAConfigErrorThatNamesTheFix() throws {
    let bad = [
        "secrets: 3\n",
        "secrets:\n  backend: wallet\n",
        "secrets:\n  backend: keychain\n  keychain: xless.keychain-db\n",
        "secrets:\n  backend: keychain\n  keychain: \"\"\n",
        "secrets:\n  backend: keychain\n  keychain: 3\n",
        "secrets:\n  backend: keychain\n  helper: pass\n",
        "secrets:\n  backend: vault\n  keychain: /tmp/x.keychain-db\n",
        "secrets:\n  backend: helper\n  helper: pass\n  keychain: /tmp/x.keychain-db\n",
        "secrets:\n  backend: helper\n",
        "secrets:\n  backend: helper\n  helper: ../../bin/sh\n",
        "secrets:\n  backend: helper\n  helper: /usr/bin/pass\n",
        "secrets:\n  backend: helper\n  helper: Pass\n",
        "secrets:\n  backend: vault\n  helper: pass\n",
        "secrets:\n  backend: helper\n  helper: pass\n  timeout: 3\n",
        "secrets:\n  backend: windows\n  helper: pass\n",
        "secrets:\n  backend: windows\n  keychain: /tmp/x.keychain-db\n",
        "secrets:\n  backend: secret-service\n  collection: \"\"\n",
        "secrets:\n  backend: secret-service\n  collection: 3\n",
        "secrets:\n  backend: secret-service\n  allow-plain: yes please\n",
        "secrets:\n  backend: secret-service\n  helper: secret-tool\n",
        "secrets:\n  backend: vault\n  collection: login\n",
        "secrets:\n  backend: helper\n  helper: secret-tool\n  allow-plain: true\n",
    ]
    for text in bad {
        let (env, dir) = try config(text)
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: XlessError.self, "\(text)") { try UserConfig.secretsBackend(env: env) }
        #expect(error?.stage == .config)
        #expect(error?.fix.contains("secrets:") == true, "\(text): \(error?.fix ?? "")")
    }
}

@Test func savingTheTeamKeepsTheSecretsSetting() throws {
    let (env, dir) = try config("secrets:\n  backend: helper\n  helper: pass\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    try UserConfig.update(env: env) { $0.team = "ABCDE12345" }
    #expect(try UserConfig.secretsBackend(env: env) == .helper("pass"))
    #expect(try UserConfig.load(env: env).team == "ABCDE12345")
}

@Test func helperNamesAreShort() {
    #expect(SecretsBackend.isValidHelperName("pass"))
    #expect(SecretsBackend.isValidHelperName("secret-tool"))
    #expect(SecretsBackend.isValidHelperName("1password.cli_2"))
    #expect(!SecretsBackend.isValidHelperName(""))
    #expect(!SecretsBackend.isValidHelperName("-pass"))
    #expect(!SecretsBackend.isValidHelperName("a/b"))
    #expect(!SecretsBackend.isValidHelperName(String(repeating: "a", count: 65)))
}

@Test func migrateNamesEveryBackend() throws {
    let vault = SecretsBackend.vault
    #expect(try SecretsBackend.named("vault", configured: vault) == .vault)
    #expect(try SecretsBackend.named("helper:pass", configured: vault) == .helper("pass"))
    #expect(try SecretsBackend.named("keychain", configured: vault) == .keychain(nil))
    #expect(try SecretsBackend.named("keychain:/Users/me/x.keychain-db", configured: vault) == .keychain("/Users/me/x.keychain-db"))
    #expect(try SecretsBackend.named("windows", configured: vault) == .windows)
    #expect(try SecretsBackend.named("secret-service", configured: vault) == .secretService(collection: nil, allowPlain: false))
    #expect(try SecretsBackend.named("secret-service:Work keys", configured: vault) == .secretService(collection: "Work keys", allowPlain: false))
    for backend: SecretsBackend in [.vault, .helper("pass"), .keychain(nil), .keychain("/k.keychain-db"), .windows,
                                    .secretService(collection: nil, allowPlain: false), .secretService(collection: "Work", allowPlain: false)] {
        #expect(try SecretsBackend.named(backend.name, configured: .vault) == backend, "\(backend.name)")
    }
}

@Test func aBareSystemBackendTakesConfigYmlsSettingsForIt() throws {
    #expect(try SecretsBackend.named("keychain", configured: .keychain("/k.keychain-db")) == .keychain("/k.keychain-db"))
    let service = SecretsBackend.secretService(collection: "Work", allowPlain: true)
    #expect(try SecretsBackend.named("secret-service", configured: service) == service)
    #expect(try SecretsBackend.named("secret-service:Other", configured: service) == .secretService(collection: "Other", allowPlain: true))
    #expect(try SecretsBackend.named("keychain", configured: service) == .keychain(nil))
}

@Test func aBackendNameThatIsNoneIsRefusedWithTheList() throws {
    for text in ["", "wallet", "helper", "helper:", "helper:a/b", "keychain:relative", "secret-service:", "vault:x", "windows:x", "Vault"] {
        do {
            _ = try SecretsBackend.named(text, configured: .vault)
            Issue.record("\(text) was taken")
        } catch let e as XlessError {
            #expect(e.fix.contains("helper:<name>"), "\(text): \(e.fix)")
        }
    }
}

@Test func theLineToSetInConfigYmlReadsBackAsTheSameBackend() throws {
    #expect(SecretsBackend.helper("pass").configLine == "secrets: { backend: helper, helper: pass }")
    #expect(SecretsBackend.keychain("/Users/me/My Keys.keychain-db").configLine == "secrets: { backend: keychain, keychain: \"/Users/me/My Keys.keychain-db\" }")
    for backend: SecretsBackend in [.vault, .helper("1password.cli_2"), .keychain(nil), .keychain("/Users/me/My \"Keys\".keychain-db"), .windows,
                                    .secretService(collection: "true", allowPlain: true), .secretService(collection: "Work: keys", allowPlain: false),
                                    .secretService(collection: nil, allowPlain: false)] {
        let (env, dir) = try config(backend.configLine + "\n")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try UserConfig.secretsBackend(env: env) == backend, "\(backend.configLine)")
    }
}

@Test func settingTheSecretsBackendKeepsTheRestOfConfigYml() throws {
    let (env, dir) = try config("team: ABCDE12345\nunlock: { keep: never }\nsecrets:\n  backend: helper\n  helper: pass\n")
    defer { try? FileManager.default.removeItem(at: dir) }
    for backend: SecretsBackend in [.keychain("/k.keychain-db"), .secretService(collection: "Work", allowPlain: true), .windows,
                                    .secretService(collection: nil, allowPlain: false), .helper("pass"), .keychain(nil), .vault] {
        try UserConfig.setSecretsBackend(backend, env: env)
        #expect(try UserConfig.secretsBackend(env: env) == backend)
        #expect(try UserConfig.load(env: env).team == "ABCDE12345")
        #expect(try String(contentsOf: UserConfig.file(env: env), encoding: .utf8).contains("keep: never"))
    }
}
