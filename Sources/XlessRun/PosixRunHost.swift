#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
import CXlessProcess
import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif

/// macOS and Linux.
public final class PosixRunHost: RunHost {
    struct Failure: Error, CustomStringConvertible {
        let code: Int32
        var description: String {
            code < 0 ? "the sockets of Windows cannot be closed to it (seccomp: \(String(cString: strerror(-code)))); see docs/security.md#in-wsl" : String(cString: strerror(code))
        }
    }

    /// This process's arguments that are not UTF-8, by the bytes of what `arguments` makes of them: for a step they are the bytes
    /// that they were.
    private let words: [[UInt8]: [UInt8]]
    /// Its variables (`NAME=value`), where one is not UTF-8, by what Swift makes of their names.
    private let variables: [String: [[UInt8]]]

    /// This process's arguments. What is not UTF-8 in them is U+FFFD, and as many more of those as tell them apart.
    public static var arguments: [String] { texts(strings(UnsafePointer(CommandLine.unsafeArgv))) }

    static func texts(_ words: [[UInt8]]) -> [String] {
        var known: [[UInt8]: String] = [:], taken: Set<[UInt8]> = []
        for word in words {
            guard let text = utf8(word) else { continue }
            known[word] = text
            taken.insert(word)
        }
        return words.map { word in
            if let text = known[word] { return text }
            var text = String(decoding: word, as: UTF8.self)
            while !taken.insert(Array(text.utf8)).inserted { text += "\u{FFFD}" }
            known[word] = text
            return text
        }
    }

    /// nil: they are not UTF-8.
    static func utf8(_ bytes: [UInt8]) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        return text.utf8.elementsEqual(bytes) ? text : nil
    }

    private static func strings(_ list: UnsafePointer<UnsafeMutablePointer<CChar>?>?) -> [[UInt8]] {
        var out: [[UInt8]] = [], next = list
        while let here = next, let text = here.pointee {
            out.append(UnsafeBufferPointer(start: text, count: strlen(text)).map { UInt8(bitPattern: $0) })
            next = here + 1
        }
        return out
    }

    private static func name(_ variable: [UInt8]) -> ArraySlice<UInt8> { variable.prefix { $0 != UInt8(ascii: "=") } }

    public let isWSL: Bool
    /// What a confined step runs under.
    private let filter: Filter?
    private let root: String
    private struct Filter: @unchecked Sendable { let pointer: UnsafePointer<xless_filter> } // (it points at what never changes)
    /// The children that this process has from before `keepOrphans`.
    private let ownChildren = Children()

    public convenience init() { self.init(isWSL: xless_is_wsl_kernel() == 1) }

    /// - Parameter root: where the system's files that tell of Windows are, in tests.
    init(isWSL: Bool, filter: UnsafePointer<xless_filter> = xless_windows_filter(), root: String = "") {
        self.root = root
        self.isWSL = isWSL
        self.filter = isWSL ? Filter(pointer: filter) : nil
        let given = Self.strings(UnsafePointer(CommandLine.unsafeArgv))
        words = Dictionary(zip(Self.texts(given).map { Array($0.utf8) }, given)) { first, _ in first }.filter { $0.key != $0.value }
        variables = Dictionary(grouping: Self.strings(xless_environment())) { String(decoding: Self.name($0), as: UTF8.self) }
            .filter { $0.value.contains { Self.utf8($0) == nil } }
        // Output nobody reads any more must not end the run before it has cleaned up.
        signal(SIGPIPE, SIG_IGN)
        // Ignored (xless may have been started so), the system would keep no step's exit code.
        signal(SIGCHLD, SIG_DFL)
    }

    public var windowsInReach: WindowsReach { isWSL ? .look(root: root) : WindowsReach() }

    public func wslBuildProblems(executable: String, secretPlaces: [String]) -> [String] { WSLBuildCheck.here(executable: executable, secretPlaces: secretPlaces).problems() }

    public var processID: Int32 { getpid() }
    public var now: Date { Date() }

    public var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private func systemName<T>(_ field: (utsname) -> T) -> String {
        var name = utsname()
        guard uname(&name) == 0 else { return "" }
        return withUnsafeBytes(of: field(name)) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    public var hostName: String { systemName { $0.nodename } }

    /// By the machine's own ID, which stays as it is when its name follows the network. A container (it has a PID namespace of its
    /// own) has none but what its image may have: it is known by the system it is on and its name.
    public var machine: String {
        #if os(macOS)
        var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 1, tv_nsec: 0)
        return gethostuuid(&id, &wait) == 0 ? Self.machine(id.map { String(format: "%02x", $0) }.joined()) : ""
        #else
        let firstNamespace = "pid:[4026531836]" // PROC_PID_INIT_INO, the same on every Linux
        if namespace == firstNamespace {
            let id = Self.word("/etc/machine-id")
            if id.wholeMatch(of: /[0-9a-f]{32}/) != nil { return Self.machine(id) }
        }
        let boot = self.boot
        return boot.isEmpty ? "" : Self.machine(boot, hostName)
        #endif
    }

    public var boot: String { isMac ? "" : Self.word("/proc/sys/kernel/random/boot_id") }

    public var namespace: String {
        var name = [CChar](repeating: 0, count: 256)
        let n = isMac ? 0 : readlink("/proc/self/ns/pid", &name, name.count)
        return n > 0 ? String(decoding: name[..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
    }

    public var container: String {
        isMac ? "" : Self.container((try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8)) ?? "")
    }

    /// By what is mounted on /etc/hostname (proc_pid_mountinfo(5): the fourth word is the path in its file system, the fifth where
    /// it is mounted): docker, podman and containerd keep that file in a directory that has the container's ID, 64 hex digits.
    static func container(_ mounts: String) -> String {
        let words = mounts.split(separator: "\n").map { $0.split(separator: " ") }
        guard let root = words.last(where: { $0.count > 4 && $0[4] == "/etc/hostname" })?[3],
              let id = root.split(separator: "/").last(where: { $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) }) else { return "" }
        return machine(String(id))
    }

    /// A hash, as machine-id(5) asks for: the ID itself is nobody else's to know.
    static func machine(_ ids: String...) -> String {
        if ids == [""] { return "" }
        let code = HMAC<SHA256>.authenticationCode(for: Data("xless: the machine of a work copy's lock".utf8), using: SymmetricKey(data: Data(ids.joined(separator: "\n").utf8)))
        return String(code.map { String(format: "%02x", $0) }.joined().prefix(32))
    }

    /// The first word of a file; empty: there is none.
    private static func word(_ file: String) -> String {
        ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }

    public var architecture: String { ["arm64", "aarch64"].contains(systemName { $0.machine }) ? "arm64" : "amd64" }

    public var currentDirectory: String {
        let pwd = ProcessInfo.processInfo.environment["PWD"] ?? ""
        return RunText.isAbsolute(pwd) && isSame(pwd, ".") == true ? pwd : FileManager.default.currentDirectoryPath
    }

    public func show(_ line: String) { write(Array("\(line)\n".utf8), to: 1) }
    public func say(_ line: String) { write(Array("\(line)\n".utf8), to: 2) }

    private func write(_ bytes: [UInt8], to descriptor: Int32) {
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { systemWrite(descriptor, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return }
            sent += n
        }
    }

    public func program(_ name: String, path: String?) -> String? {
        func runs(_ file: String) -> Bool { isFile(file) && access(file, X_OK) == 0 }
        if name.utf8.contains(UInt8(ascii: "/")) { return runs(name) ? name : nil }
        for directory in RunText.cut(path ?? "/usr/bin:/bin", at: ":", keepingEmpty: true) {
            let file = (directory.isEmpty ? "." : directory) + "/" + name
            if runs(file) { return file }
        }
        return nil
    }

    public func start(_ step: RunStep) throws -> StartedStep {
        guard let path = program(step.words[0], path: step.environment["PATH"]) else { throw Failure(code: ENOENT) }
        var out: Int32 = -1, reading: Int32 = -1, quiet: Int32 = -1
        defer { for descriptor in [out, quiet] where descriptor >= 0 { close(descriptor) } }
        var shows = false
        switch step.output {
        case .shown: break
        case .file(let file):
            out = open(file, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard out >= 0 else { throw Failure(code: errno) }
        case .captured, .both:
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else { throw Failure(code: errno) }
            (reading, out) = (ends[0], ends[1])
            for descriptor in ends { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
            shows = step.output == .both
        }
        if step.quiet { quiet = open("/dev/null", O_WRONLY | O_CLOEXEC) }
        var pid: Int32 = 0
        let code = withStrings(bytes(step.words)) { words in
            withStrings(bytes(step.environment)) { environment in
                xless_spawn_step(path, words, environment, step.directory, out, quiet, step.confined ? filter?.pointer : nil, &pid)
            }
        }
        guard code == 0 else {
            if reading >= 0 { close(reading) }
            throw Failure(code: code)
        }
        return StartedStep(pid: pid, reading: reading >= 0 ? reading : nil, shows: shows)
    }

    public func finish(_ step: StartedStep) -> (code: Int32, output: String) {
        var output: [UInt8] = []
        if let reading = step.reading {
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                let n = read(reading, &buffer, buffer.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                if step.shows { write(Array(buffer[..<n]), to: 1) }
                output += buffer[..<n]
            }
            close(reading)
        }
        var status: Int32 = 0
        while waitpid(step.pid, &status, 0) < 0 { if errno != EINTR { return (1, String(decoding: output, as: UTF8.self)) } }
        return (code(status), String(decoding: output, as: UTF8.self))
    }

    private func code(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }

    public func finish(_ step: StartedStep, within seconds: Double, unless stopped: () -> Bool) -> (code: Int32, output: String)? {
        var output: [UInt8] = [], reading = step.reading
        if let reading { _ = fcntl(reading, F_SETFL, O_NONBLOCK) }
        defer { if let reading { close(reading) } }
        var buffer = [UInt8](repeating: 0, count: 16384)
        /// Takes what is there.
        func take() {
            while let descriptor = reading {
                let n = read(descriptor, &buffer, buffer.count)
                if n > 0 {
                    output += buffer[..<n]
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    close(descriptor)
                    reading = nil
                } else if errno == EAGAIN { return }
            }
        }
        let start = xless_clock_awake_ms()
        while true {
            var status: Int32 = 0
            let ended = waitpid(step.pid, &status, WNOHANG)
            take()
            if ended == step.pid { return (code(status), String(decoding: output, as: UTF8.self)) }
            if ended < 0, errno != EINTR { return (1, String(decoding: output, as: UTF8.self)) }
            if stopped() || Double(xless_clock_awake_ms() - start) >= seconds * 1000 { return nil }
            pause(0.02)
        }
    }

    public func become(_ words: [String], environment: [String: String]) -> String {
        guard let path = program(words[0], path: environment["PATH"]) else { return String(cString: strerror(ENOENT)) }
        withStrings(bytes(words)) { words in
            withStrings(bytes(environment)) { environment in
                signal(SIGPIPE, SIG_DFL)
                _ = execve(path, words, environment)
            }
        }
        return String(cString: strerror(errno))
    }

    private func bytes(_ words: [String]) -> [[UInt8]] { words.map { Array($0.utf8) }.map { self.words[$0] ?? $0 } }

    /// Those that have the value that they were given are the bytes that they were, also those whose names Swift takes for one.
    private func bytes(_ environment: [String: String]) -> [[UInt8]] {
        environment.flatMap { name, value -> [[UInt8]] in
            let given = variables[name] ?? []
            func isSame(_ variable: [UInt8]) -> Bool {
                String(decoding: variable.dropFirst(Self.name(variable).count + 1), as: UTF8.self).utf8.elementsEqual(value.utf8)
            }
            guard given.contains(where: isSame) else { return [Array("\(name)=\(value)".utf8)] }
            return Dictionary(grouping: given, by: Self.name).values.map { named in named.first(where: isSame) ?? named[0] }
        }
    }

    private func withStrings<R>(_ strings: [[UInt8]], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
        var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { text in (text + [0]).withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { strdup($0.baseAddress!) } } } + [nil]
        defer { for pointer in pointers { free(pointer) } }
        return pointers.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }

    public func onStop(_ stop: @escaping @Sendable (Int32) -> Void) throws {
        let descriptor = xless_take_stop_signals()
        guard descriptor >= 0 else { throw Failure(code: -descriptor) }
        Thread.detachNewThread {
            xless_cleans_up()
            var signal: UInt8 = 0
            while true {
                let n = read(descriptor, &signal, 1)
                if n == 1 { stop(128 + Int32(signal)) } else if !(n < 0 && errno == EINTR) { return }
            }
        }
    }

    public var stopping: Bool { xless_stop_signal() != 0 }
    public var stops: Int { Int(xless_stops()) }
    public func end(_ code: Int32) -> Never { xless_end_run(code) }
    public func removeOnFault(_ path: String, isDirectory: Bool) { _ = xless_remove_when_ended(path, isDirectory ? 1 : 0) }

    public func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) && !ps(["-o", "stat=", "-p", "\(pid)"]).hasPrefix("Z")
    }

    public func started(_ pid: Int32) -> String { ps(["-o", "lstart=", "-p", "\(pid)"]) }
    public func commandLine(_ pid: Int32) -> String { ps(["-o", "command=", "-p", "\(pid)"]) }

    public func mark(_ pid: Int32) -> String { Self.mark(xless_process_start(pid), boot: boot, isMac: isMac) }

    /// On Linux a start counts from the system's: without a word on which that was it marks nothing.
    static func mark(_ start: UInt64, boot: String, isMac: Bool) -> String {
        if start == 0 { return "" }
        return isMac ? "\(start)" : boot.isEmpty ? "" : "\(boot) \(start)"
    }

    public func programFile(_ pid: Int32) -> String {
        var path = [UInt8](repeating: 0, count: 4096)
        let n = path.withUnsafeMutableBytes { xless_process_program(pid, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count) }
        return n > 0 ? String(decoding: path[..<n], as: UTF8.self) : ""
    }

    public func children() -> [Int32: [Int32]] {
        var out: [Int32: [Int32]] = [:]
        for line in RunText.lines(ps(["-A", "-o", "pid=,ppid="])) {
            let ids = line.split(separator: " ").compactMap { Int32($0) }
            if ids.count == 2 { out[ids[1], default: []].append(ids[0]) }
        }
        return out
    }

    /// Empty where `ps` cannot be run, as when the process is not there.
    private func ps(_ arguments: [String]) -> String {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let step = RunStep(["ps"] + arguments, environment: ["PATH": path, "LC_ALL": "C", "TZ": "UTC0"], output: .captured, quiet: true)
        guard let started = try? start(step) else { return "" }
        return finish(started).output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class Children: @unchecked Sendable {
        private let lock = NSLock()
        private var all: Set<Int32> = []
        var known: Set<Int32> {
            get { lock.withLock { all } }
            set { lock.withLock { all = newValue } }
        }
    }

    public func keepOrphans() -> Bool {
        guard let now = Self.ownChildren(), xless_keep_orphans(1) == 0 else { return false }
        ownChildren.known = now
        return true
    }

    /// Asks first (SIGTERM), for a second. A child's number is its own until it is waited for, which nothing but this does.
    public func endOrphans(within seconds: Double) -> (ended: [String], left: [String]) {
        defer { _ = xless_keep_orphans(0) }
        let before = ownChildren.known, start = xless_clock_awake_ms()
        var asked: Set<Int32> = [], ended: [String] = []
        while true {
            let late = Double(xless_clock_awake_ms() - start) / 1000
            guard let children = Self.ownChildren()?.subtracting(before) else { return (ended, ["a process that cannot be told"]) }
            // Those that the kernel's list has are all there are when it has none but the own ones, and nothing can have been missed.
            if children.isEmpty, !before.isEmpty || xless_has_children() == 0 { return (ended, []) }
            if late >= seconds { return (ended, children.isEmpty ? ["a process that cannot be told"] : children.sorted().map(Self.name)) }
            for child in children {
                if !asked.contains(child), !Self.isDead(child) {
                    asked.insert(child)
                    ended.append(Self.name(child))
                    kill(child, SIGTERM)
                } else if late >= 1 { kill(child, SIGKILL) }
            }
            for child in children where xless_reap_orphan(child) == 1 { asked.remove(child) } // its number may be another one's now
            pause(0.01)
        }
    }

    /// The children of every thread of this process; nil: they cannot be told.
    private static func ownChildren() -> Set<Int32>? {
        guard let threads = try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/task"), !threads.isEmpty else { return nil }
        var out: Set<Int32> = []
        for thread in threads {
            guard let text = try? String(contentsOfFile: "/proc/self/task/\(thread)/children", encoding: .utf8) else {
                if FileManager.default.fileExists(atPath: "/proc/self/task/\(thread)") { return nil }
                continue
            }
            out.formUnion(text.split(separator: " ").compactMap { Int32($0) })
        }
        return out
    }

    private static func name(_ pid: Int32) -> String {
        let name = ((try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8)) ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return name.isEmpty ? "\(pid)" : name
    }

    /// Dead, and not waited for.
    private static func isDead(_ pid: Int32) -> Bool {
        guard let text = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let end = text.lastIndex(of: ")") else { return false }
        return ["Z", "X"].contains(text[text.index(after: end)...].split(separator: " ").first)
    }

    public func terminate(_ pid: Int32) { if pid > 1 { kill(pid, SIGTERM) } }
    public func pause(_ seconds: Double) { usleep(UInt32(seconds * 1_000_000)) }

    public func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    public func physicalPath(_ path: String) -> String? {
        #if os(macOS)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        return xless_physical_path(path, &buffer, buffer.count) > 0 ? String(validatingCString: buffer) : nil
        #else
        return realPath(path)
        #endif
    }

    public func isSame(_ a: String, _ b: String) -> Bool? {
        var x = stat(), y = stat()
        guard stat(a, &x) == 0, stat(b, &y) == 0 else { return nil }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    public func isThere(_ path: String, followed: Bool) -> Bool? {
        var info = stat()
        guard (followed ? stat(path, &info) : lstat(path, &info)) != 0 else { return true }
        return errno == ENOENT ? false : nil
    }

    public func isReadable(_ path: String) -> Bool { access(path, R_OK) == 0 }

    public func isFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    public func isPrivateDirectory(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700,
              let real = realPath(path) else { return false }
        return real.utf8.elementsEqual(path.utf8)
    }

    public func ownFile(_ path: String) -> String? {
        // (O_NONBLOCK: opening a FIFO waits for who writes to it.)
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { return nil }
        var bytes: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(descriptor, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { return nil }
            if n == 0 { return Self.utf8(bytes) }
            bytes += buffer[..<n]
        }
    }

    public func temporaryFile() throws -> String {
        let given = ProcessInfo.processInfo.environment["TMPDIR"] ?? ""
        let directory = given.isEmpty ? "/tmp" : given.utf8.last == UInt8(ascii: "/") && given != "/" ? String(given.dropLast()) : given
        var template = Array("\(directory)/xless-run.XXXXXXXXXX".utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw Failure(code: errno) }
        close(descriptor)
        return String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func link(_ file: String, _ path: String) -> Bool { systemLink(file, path) == 0 }
    public func rename(_ file: String, _ path: String) -> Bool { systemRename(file, path) == 0 }
    public func makeDirectory(_ path: String) -> Bool { mkdir(path, 0o777) == 0 }
    public func removeFile(_ path: String) { unlink(path) }
    public func removeEmptyDirectory(_ path: String) { rmdir(path) }
    public func removeTree(_ path: String) { try? FileManager.default.removeItem(atPath: path) }
}

// The methods above have the names of these.
private func systemLink(_ a: String, _ b: String) -> Int32 { link(a, b) }
private func systemRename(_ a: String, _ b: String) -> Int32 { rename(a, b) }
private func systemWrite(_ descriptor: Int32, _ bytes: UnsafeRawPointer?, _ count: Int) -> Int { write(descriptor, bytes, count) }
#endif
