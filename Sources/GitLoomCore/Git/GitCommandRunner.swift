import Foundation

/// Raw output captured from a read-only Git CLI invocation.
public struct GitExecutionResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let stdoutLimitExceeded: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, stdoutLimitExceeded: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutLimitExceeded = stdoutLimitExceeded
    }

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        String(decoding: stderr, as: UTF8.self)
    }
}

private final class PipeBuffersBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var stdoutLimitExceeded = false

    func setStdout(_ data: Data, limitExceeded: Bool = false) {
        lock.lock()
        stdout = data
        stdoutLimitExceeded = limitExceeded
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderr = data
        lock.unlock()
    }

    func snapshot() -> (stdout: Data, stderr: Data, stdoutLimitExceeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (stdout, stderr, stdoutLimitExceeded)
    }
}

/// Thread-safe cancellation box coordinating Process termination with Swift Task cancellation.
private final class ProcessCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    func register(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled {
            return false
        }
        self.process = process
        return true
    }

    func cancel() {
        let target: Process?
        lock.lock()
        isCancelled = true
        target = process
        lock.unlock()

        if let target, target.isRunning {
            target.terminate()
        }
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }
}

/// Executes local, offline, read-only Git commands with strict safety flags and deadlock-free pipe reading.
public final class GitCommandRunner: Sendable {
    public let gitExecutablePath: String

    public static let mandatoryGlobalFlags: [String] = [
        "--no-optional-locks",
        "-c", "core.fsmonitor=false",
        "-c", "gc.auto=0",
        "-c", "maintenance.auto=false",
        "-c", "log.showSignature=false",
        "-c", "protocol.allow=never",
        "-c", "diff.external=",
        "-c", "diff.submodule=short",
        "-c", "core.quotepath=false"
    ]

    public static let mandatoryEnvironment: [String: String] = [
        "LC_ALL": "C",
        "LANG": "C",
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_ALLOW_PROTOCOL": "",
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "HOME": "/var/empty",
        "PATH": "/usr/bin:/bin"
    ]

    public init(gitExecutablePath: String = "/usr/bin/git") {
        self.gitExecutablePath = gitExecutablePath
    }

    /// Validates that `gitExecutablePath` exists and is executable.
    public func validateExecutable() throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: gitExecutablePath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw RepositoryOpenError.gitExecutableUnavailable(
                details: "Git binary not found at \(gitExecutablePath)"
            )
        }
        guard fm.isExecutableFile(atPath: gitExecutablePath) else {
            throw RepositoryOpenError.gitExecutableUnavailable(
                details: "Git binary is not executable at \(gitExecutablePath)"
            )
        }
    }

    /// Runs a read-only Git subcommand in `repoPath` (if provided) with concurrent stdout/stderr drainage.
    public func run(
        repoPath: String? = nil,
        args: [String],
        stdinData: Data? = nil,
        maxStdoutBytes: Int? = nil,
        configuration: [String: String] = [:]
    ) async throws -> GitExecutionResult {
        try Task.checkCancellation()
        try validateExecutable()

        var fullArgs = Self.mandatoryGlobalFlags
        if let repoPath {
            fullArgs.append("-C")
            fullArgs.append(repoPath)
        }
        fullArgs.append(contentsOf: args)

        var environment = Self.mandatoryEnvironment
        if !configuration.isEmpty {
            environment["GIT_CONFIG_COUNT"] = String(configuration.count)
            for (index, entry) in configuration.enumerated() {
                environment["GIT_CONFIG_KEY_\(index)"] = entry.key
                environment["GIT_CONFIG_VALUE_\(index)"] = entry.value
            }
        }

        let cancellationBox = ProcessCancellationBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: gitExecutablePath)
                process.arguments = fullArgs
                process.environment = environment

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdinPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                } else {
                    process.standardInput = FileHandle.nullDevice
                    stdinPipe = nil
                }

                let group = DispatchGroup()
                let buffers = PipeBuffersBox()

                // Register process termination BEFORE process.run() so fast-exiting processes
                // never race with waitUntilExit() on a separate thread.
                group.enter()
                process.terminationHandler = { _ in
                    group.leave()
                }

                guard cancellationBox.register(process) else {
                    process.terminationHandler = nil
                    group.leave()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    continuation.resume(
                        throwing: RepositoryOpenError.gitExecutableUnavailable(
                            details: error.localizedDescription
                        )
                    )
                    return
                }

                if cancellationBox.cancelled {
                    if process.isRunning {
                        process.terminate()
                    }
                }

                if let stdinPipe, let stdinData {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let writer = stdinPipe.fileHandleForWriting
                        if !stdinData.isEmpty {
                            try? writer.write(contentsOf: stdinData)
                        }
                        try? writer.close()
                        group.leave()
                    }
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let handle = stdoutPipe.fileHandleForReading
                    if let maxStdoutBytes {
                        let limit = max(0, maxStdoutBytes)
                        var data = Data()
                        var limitExceeded = false
                        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                            let remaining = limit - data.count
                            data.append(contentsOf: chunk.prefix(remaining))
                            if chunk.count > remaining, !limitExceeded {
                                limitExceeded = true
                                if process.isRunning {
                                    process.terminate()
                                }
                            }
                        }
                        buffers.setStdout(data, limitExceeded: limitExceeded)
                    } else {
                        buffers.setStdout((try? handle.readToEnd()) ?? Data())
                    }
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    buffers.setStderr(data)
                    group.leave()
                }

                group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    if cancellationBox.cancelled || Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let (out, err, stdoutLimitExceeded) = buffers.snapshot()
                    continuation.resume(
                        returning: GitExecutionResult(
                            exitCode: process.terminationStatus,
                            stdout: out,
                            stderr: err,
                            stdoutLimitExceeded: stdoutLimitExceeded
                        )
                    )
                }
            }
        } onCancel: {
            cancellationBox.cancel()
        }
    }
}
