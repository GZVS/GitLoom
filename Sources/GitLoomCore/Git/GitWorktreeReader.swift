import Foundation

/// A checkout registered in a repository's local worktree metadata.
public struct LocalWorktree: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let branch: String?
    public let isPrunable: Bool
}

public struct GitWorktreeReader: Sendable {
    private let runner: GitCommandRunner

    public init(runner: GitCommandRunner = GitCommandRunner()) {
        self.runner = runner
    }

    public func list(in repository: RepositoryIdentity) async throws -> [LocalWorktree] {
        let result = try await runner.run(
            repoPath: repository.workingTreePath,
            args: ["worktree", "list", "--porcelain", "-z"]
        )
        guard result.exitCode == 0 else {
            throw RepositoryOpenError.corruptedRepository(details: result.stderrString)
        }
        return Self.parse(result.stdout)
    }

    static func parse(_ data: Data) -> [LocalWorktree] {
        var worktrees: [LocalWorktree] = []
        var path: String?
        var branch: String?
        var isBare = false
        var isPrunable = false

        for field in data.split(separator: 0, omittingEmptySubsequences: false) {
            if field.isEmpty {
                if let path, !isBare {
                    worktrees.append(LocalWorktree(path: path, branch: branch, isPrunable: isPrunable))
                }
                path = nil
                branch = nil
                isBare = false
                isPrunable = false
                continue
            }

            let value = String(decoding: field, as: UTF8.self)
            if value.hasPrefix("worktree ") {
                path = String(value.dropFirst("worktree ".count))
            } else if value.hasPrefix("branch refs/heads/") {
                branch = String(value.dropFirst("branch refs/heads/".count))
            } else if value == "bare" {
                isBare = true
            } else if value == "prunable" || value.hasPrefix("prunable ") {
                isPrunable = true
            }
        }
        return worktrees
    }
}
