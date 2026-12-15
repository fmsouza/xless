import Foundation

/// One process of a run. Its words go to the system as they are, never through a shell.
public struct RunStep: Sendable, Equatable {
    public enum Output: Sendable, Equatable {
        case shown
        /// Returned, and not shown.
        case captured
        /// Shown, and returned.
        case both
        /// Written to this file (0600), and not shown.
        case file(String)
    }

    public var words: [String]
    public var environment: [String: String]
    public var directory: String?
    public var output = Output.shown
    /// Its standard error goes nowhere: a question whose answer is its exit code.
    public var quiet = false
    /// On the kernel of WSL it, and all that it starts, gets no socket of Windows' (docs/security.md#in-wsl): a step that builds, and
    /// a program that reads the project. Not the docker client, and not an xless that may ask a credential helper, which either may be
    /// or may start a program of Windows (the tools of every xless are, whatever it is itself).
    public var confined = false

    public init(_ words: [String], environment: [String: String], directory: String? = nil, output: Output = .shown, quiet: Bool = false, confined: Bool = false) {
        self.words = words
        self.environment = environment
        self.directory = directory
        self.output = output
        self.quiet = quiet
        self.confined = confined
    }
}

/// A step that runs.
public struct StartedStep: Sendable {
    public let pid: Int32
    /// Where its output comes from, when it is returned.
    public let reading: Int32?
    let shows: Bool
}

/// What a run needs of the system it is on. Everything else in this library is the same everywhere: a host for another
/// system is another implementation of this.
public protocol RunHost: AnyObject, Sendable {
    var processID: Int32 { get }
    var hostName: String { get }
    /// What tells this machine from another one, whatever its name is now (not its own ID, but a hash); empty: unknown.
    var machine: String { get }
    /// What tells this start of the system from another one, as the first word of `mark` does; empty: unknown (macOS has none).
    var boot: String { get }
    /// The PID namespace, where a system has such: a process of another one has another PID here, or is not to be seen. Empty:
    /// unknown (macOS has none).
    var namespace: String { get }
    /// What tells this container from another one: a hash of the ID that its runtime gave it, which it keeps when the system is
    /// started again (another machine has no such copy, but a copy of this one). Empty: not in a container, or its ID is not to be seen.
    var container: String { get }
    /// As the images' names have it: arm64 or amd64.
    var architecture: String { get }
    var isMac: Bool { get }
    /// The kernel is that of WSL, where what a build does natively may become root (docs/security.md#in-wsl).
    var isWSL: Bool { get }
    /// What of Windows a native build gets at all the same, in WSL.
    var windowsInReach: WindowsReach { get }
    /// Why this is not xless's own WSL distribution as a build started by the Windows xless needs it (`WSLBuildCheck`), one sentence
    /// each; empty: it is. `executable` is the xless that runs, `store` this user's secret store.
    func wslBuildProblems(executable: String, secretPlaces: [String]) -> [String]
    /// From here on this process is the parent of what its descendants leave behind when they end (a Linux child subreaper): all that
    /// a step started can be found, whatever session it is in. False: not here.
    func keepOrphans() -> Bool
    /// Ends every process that this one became the parent of since, those that they leave too, and is none's parent any more: the
    /// names of what still ran, and of what could not be ended in this time. (What a child from before left meanwhile is ended as
    /// well: it cannot be told from the steps'.)
    func endOrphans(within seconds: Double) -> (ended: [String], left: [String])
    var now: Date { get }
    /// The directory a relative path starts at, as the user sees it (`$PWD`).
    var currentDirectory: String { get }

    /// A line on standard output, and one on standard error.
    func show(_ line: String)
    func say(_ line: String)

    /// The file that running `name` starts; nil: there is none.
    func program(_ name: String, path: String?) -> String?
    func start(_ step: RunStep) throws -> StartedStep
    /// Waits for it; its exit code (128 + the signal that ended it) and what it printed, when that is returned.
    func finish(_ step: StartedStep) -> (code: Int32, output: String)
    /// The same, for so long at most, or until `stopped`; nil: it still runs.
    func finish(_ step: StartedStep, within seconds: Double, unless stopped: () -> Bool) -> (code: Int32, output: String)?
    /// Becomes `words`; comes back only when it cannot be started, with why.
    func become(_ words: [String], environment: [String: String]) -> String

    /// From here on a request to stop the run (a signal that would end it) is given to `stop`, on a thread of its own, with the
    /// exit code it asks for.
    func onStop(_ stop: @escaping @Sendable (Int32) -> Void) throws
    /// Whether the run has been asked to stop.
    var stopping: Bool { get }
    /// How many times.
    var stops: Int { get }
    /// Ends this process now.
    func end(_ code: Int32) -> Never
    /// A fault of this process's own that leaves no chance to clean up removes `path` too (a directory: once it is empty).
    func removeOnFault(_ path: String, isDirectory: Bool)

    /// The process runs (and is not a dead one nobody waited for), whoever's it is.
    func isRunning(_ pid: Int32) -> Bool
    /// When it started, the same text whoever asks; empty: unknown.
    func started(_ pid: Int32) -> String
    func commandLine(_ pid: Int32) -> String
    /// What tells the process from a later one that has its PID, whatever happens to the clock; empty: unknown.
    func mark(_ pid: Int32) -> String
    /// The file it runs; empty: unknown.
    func programFile(_ pid: Int32) -> String
    /// The processes of this machine, by the process that started them.
    func children() -> [Int32: [Int32]]
    func terminate(_ pid: Int32)
    func pause(_ seconds: Double)

    /// The path with every symbolic link resolved; nil: there is no such file (or it is not to be seen, or not in UTF-8).
    func realPath(_ path: String) -> String?
    /// The path as the file system holds it, its links resolved. It is another one than `realPath` where macOS shows folders of
    /// its data volume (/System/Volumes/Data) as if they were in /, /Users among them. nil: it cannot be told.
    func physicalPath(_ path: String) -> String?
    /// The same file or directory, whatever the spellings; nil: one is not there (or not to be seen).
    func isSame(_ a: String, _ b: String) -> Bool?
    /// Something is there (the link itself, or, followed, what it leads to); false: it is known not to be; nil: it cannot be told,
    /// as below a directory that may not be searched.
    func isThere(_ path: String, followed: Bool) -> Bool?
    func isReadable(_ path: String) -> Bool
    /// A regular file, or a link to one.
    func isFile(_ path: String) -> Bool
    /// A directory of this user's (no link to one) that nobody else may use, by a path without a link in it.
    func isPrivateDirectory(_ path: String) -> Bool
    /// What a regular file of this user's has (no link to one); nil: there is no such file.
    func ownFile(_ path: String) -> String?
    /// A new empty file that only this user can read.
    func temporaryFile() throws -> String
    /// Makes `path` another name of `file`; false: there is a `path` already (or it cannot).
    func link(_ file: String, _ path: String) -> Bool
    /// `path` is `file` from now on, in one step.
    func rename(_ file: String, _ path: String) -> Bool
    /// Makes a directory that is not there; false: it is (or it cannot).
    func makeDirectory(_ path: String) -> Bool
    func removeFile(_ path: String)
    func removeEmptyDirectory(_ path: String)
    /// Removes a directory and what is in it, without following a link.
    func removeTree(_ path: String)
}

extension RunHost {
    /// A native run of a project is two processes: one that builds, with no secret, and one that signs.
    var splitsNative: Bool { isMac || isWSL }
}
