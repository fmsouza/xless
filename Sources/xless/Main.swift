import ArgumentParser
import Foundation
import XlessAgent
import XlessCore
#if !os(Windows) && !XLESS_WINDOWS_TARGETS
import XlessRun
#endif
import XlessVault

@main
enum Main {
    static func main() async {
        #if os(Windows) || XLESS_WINDOWS_TARGETS
        let (arguments, noInput) = InputGate.taking(CommandLine.arguments)
        #if os(Windows)
        WindowsProcess.start()
        if noInput { WindowsProcess.setEnvironment(InputGate.variable, "1") }
        #endif
        #else
        // `xless __agent`, which xless starts itself (`xless unlock`): before anything else, with nothing of the environment.
        if let status = AgentHost.runIfAsked(CommandLine.arguments) { exit(status) }
        // `--no-input`, of any command: also for the processes it becomes or starts.
        let (arguments, noInput) = InputGate.taking(PosixRunHost.arguments)
        if noInput { setenv(InputGate.variable, "1", 1) }
        XlessSession.take()
        ScriptProcess.path = ProcessInfo.processInfo.environment["PATH"]
        // A native install's xtool, rcodesign and Swift, first on PATH for this process and every child.
        NativeLayout.activate()
        #endif
        // A secret missing from the environment comes from the secret store, when it holds one (`xless secrets`).
        // XLESS_NO_SECRET_STORE=1 (the native build step of `xless run`, and every tool an xless runs:
        // `ChildProcess`): xless never opens the store, and it and the build tools leave the session keyring, so a
        // remembered unlock (`xless secrets unlock --remember`) is out of the build code's reach.
        let storeOff = ProcessInfo.processInfo.environment["XLESS_NO_SECRET_STORE"] == "1"
        // The unlocked data key (one passphrase per command, shared by every lookup and write) ends with the command.
        func forgetUnlock() { if !storeOff { SecretStoreCLI.forgetUnlock() } }
        if storeOff {
            KernelKeyring.leaveSession()
        } else {
            // The vault, the credential helper or the macOS Keychain, as config.yml says (`secrets.backend`).
            Secrets.install(SecretStoreCLI.fallback)
        }
        #if os(Windows)
        // What the last `xless upgrade` could not delete while the previous xless.exe ran.
        WindowsUpgrade.removeLeftovers(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        #endif
        // "xless x.y.z is out": looked up in the background, said after the command (UpdateNotice).
        let notice = UpdateNotice.begin(arguments: arguments, noInput: noInput)
        do {
            var command = try Xless.parseAsRoot(Array(HoldArguments.withDefaults(arguments).dropFirst()))
            RunningCommand.set(type(of: command))
            if var asyncCommand = command as? AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
        } catch {
            forgetUnlock()
            end(error)
        }
        forgetUnlock()
        if InputGate.refused == nil { notice?.end() }
        end(nil)
    }

    /// Ends the process for `error`. A question `--no-input` refused is the command's outcome, whatever the command made
    /// of it (a step it skipped, an error of its own).
    private static func end(_ error: (any Error)?) {
        func say(_ error: XlessError) { FileHandle.standardError.write(Data("error: \(error.description)\n".utf8)) }
        let refused = InputGate.refused
        if let refused {
            if let error = error as? XlessError, error != refused { say(error) }
            say(refused)
            exit(refused.exitCode)
        }
        guard let error else {
            #if os(Windows)
            WindowsOutput.finish()
            #endif
            return
        }
        guard let error = error as? XlessError else { Xless.exit(withError: error) }
        say(error)
        exit(error.exitCode)
    }
}

#if os(Windows)
extension FileHandle {
    func write(_ data: Data) { WindowsOutput.write(data, to: self) }
}
#endif
