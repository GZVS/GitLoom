import Foundation
import GitLoomCore

/// Helpers for building disposable, deterministic real Git repositories for tests and benchmarks.
public enum GitFixtureBuilder {
    public struct CommandError: Error, LocalizedError {
        public let command: [String]
        public let exitCode: Int32
        public let stderr: String

        public var errorDescription: String? {
            "git \(command.joined(separator: " ")) failed (\(exitCode)): \(stderr)"
        }
    }

    public static func makeTempDirectory(prefix: String = "gitloom-fixture-") throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    public static func runGit(
        in repoURL: URL? = nil,
        args: [String],
        environmentOverrides: [String: String] = [:],
        stdinData: Data? = nil
    ) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        var fullArgs: [String] = []
        if let repoURL {
            fullArgs.append("-C")
            fullArgs.append(repoURL.path)
        }
        fullArgs.append(contentsOf: args)
        process.arguments = fullArgs

        var env: [String: String] = [
            "LC_ALL": "C",
            "LANG": "C",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0",
            "HOME": "/var/empty",
            "PATH": "/usr/bin:/bin"
        ]
        for (key, value) in environmentOverrides {
            env[key] = value
        }
        process.environment = env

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

        final class FixturePipeBuffers: @unchecked Sendable {
            private let lock = NSLock()
            private var out = Data()
            private var err = Data()
            func setOut(_ d: Data) { lock.lock(); out = d; lock.unlock() }
            func setErr(_ d: Data) { lock.lock(); err = d; lock.unlock() }
            func snapshot() -> (Data, Data) { lock.lock(); defer { lock.unlock() }; return (out, err) }
        }

        let group = DispatchGroup()
        let buffers = FixturePipeBuffers()

        group.enter()
        process.terminationHandler = { _ in
            group.leave()
        }

        try process.run()

        if let stdinPipe, let stdinData {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                if !stdinData.isEmpty {
                    try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                }
                try? stdinPipe.fileHandleForWriting.close()
                group.leave()
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
            buffers.setOut(data)
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
            buffers.setErr(data)
            group.leave()
        }

        group.wait()

        let (outData, errData) = buffers.snapshot()
        if process.terminationStatus != 0 {
            throw CommandError(
                command: fullArgs,
                exitCode: process.terminationStatus,
                stderr: String(decoding: errData, as: UTF8.self)
            )
        }
        return outData
    }

    public static func initRepository(
        at url: URL,
        initialBranch: String = "main",
        userName: String = "GitLoom Fixture",
        userEmail: String = "fixture@gitloom.local"
    ) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try runGit(in: url, args: ["init", "-b", initialBranch])
        try runGit(in: url, args: ["config", "user.name", userName])
        try runGit(in: url, args: ["config", "user.email", userEmail])
    }

    /// Writes a brand-new file with `lineCount` deterministic unique lines.
    public static func writeNewFile(
        in repoURL: URL,
        relativePath: String,
        lineCount: Int,
        seed: String
    ) throws {
        let fileURL = repoURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let lines = (0..<max(0, lineCount)).map { "[\(seed)] line \($0)" }
        let content = lines.isEmpty ? "" : (lines.joined(separator: "\n") + "\n")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// Modifies an existing file by replacing the first `deletions` lines with `additions` unique lines,
    /// guaranteeing an exact `+additions / -deletions` diff against its prior content.
    public static func modifyFileDeterministically(
        in repoURL: URL,
        relativePath: String,
        additions: Int,
        deletions: Int,
        tag: String
    ) throws {
        let fileURL = repoURL.appendingPathComponent(relativePath)
        let existing = try String(contentsOf: fileURL, encoding: .utf8)
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }
        precondition(lines.count >= deletions, "Cannot delete \(deletions) lines from \(relativePath) with only \(lines.count) lines")

        let remaining = Array(lines.dropFirst(deletions))
        let inserted = (0..<max(0, additions)).map { "[\(tag)] updated line \($0)" }
        let finalLines = inserted + remaining
        let content = finalLines.isEmpty ? "" : (finalLines.joined(separator: "\n") + "\n")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    @discardableResult
    public static func commitAll(
        in repoURL: URL,
        message: String,
        isoDate: String,
        authorName: String = "Alex Rivera",
        authorEmail: String = "alex@gitloom.local",
        committerName: String? = nil,
        committerEmail: String? = nil
    ) throws -> String {
        try runGit(in: repoURL, args: ["add", "-A"])
        return try commitOnly(
            in: repoURL,
            message: message,
            isoDate: isoDate,
            authorName: authorName,
            authorEmail: authorEmail,
            committerName: committerName,
            committerEmail: committerEmail
        )
    }

    @discardableResult
    public static func commitOnly(
        in repoURL: URL,
        message: String,
        isoDate: String,
        authorName: String = "Alex Rivera",
        authorEmail: String = "alex@gitloom.local",
        committerName: String? = nil,
        committerEmail: String? = nil,
        allowEmpty: Bool = false
    ) throws -> String {
        var args = ["commit", "-m", message]
        if allowEmpty {
            args.append("--allow-empty")
        }
        try runGit(
            in: repoURL,
            args: args,
            environmentOverrides: [
                "GIT_AUTHOR_NAME": authorName,
                "GIT_AUTHOR_EMAIL": authorEmail,
                "GIT_COMMITTER_NAME": committerName ?? authorName,
                "GIT_COMMITTER_EMAIL": committerEmail ?? authorEmail,
                "GIT_AUTHOR_DATE": isoDate,
                "GIT_COMMITTER_DATE": isoDate
            ]
        )
        return try headOID(in: repoURL)
    }

    @discardableResult
    public static func mergeNoFF(
        in repoURL: URL,
        branch: String,
        message: String,
        isoDate: String,
        authorName: String = "Alex Rivera",
        authorEmail: String = "alex@gitloom.local"
    ) throws -> String {
        try runGit(
            in: repoURL,
            args: ["merge", "--no-ff", branch, "-m", message],
            environmentOverrides: [
                "GIT_AUTHOR_NAME": authorName,
                "GIT_AUTHOR_EMAIL": authorEmail,
                "GIT_COMMITTER_NAME": authorName,
                "GIT_COMMITTER_EMAIL": authorEmail,
                "GIT_AUTHOR_DATE": isoDate,
                "GIT_COMMITTER_DATE": isoDate
            ]
        )
        return try headOID(in: repoURL)
    }

    public static func headOID(in repoURL: URL) throws -> String {
        let data = try runGit(in: repoURL, args: ["rev-parse", "HEAD"])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func resolveCommitOID(in repoURL: URL, rev: String) throws -> String {
        let data = try runGit(in: repoURL, args: ["rev-parse", rev])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
