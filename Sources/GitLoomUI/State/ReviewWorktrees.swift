import Foundation
import GitLoomCore

struct WorktreeRequest: Hashable, Sendable {
    let repository: RepositoryIdentity?
    let session: UUID?
    let pins: [String]
}

struct WorktreeOverview: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let displayName: String
    let branch: String?
    let pendingPaths: Int?
    let upstream: UpstreamStatus?
    let isPinned: Bool
    let isCurrent: Bool
    let isLinked: Bool
    let error: String?

    static func current(_ snapshot: RepositorySnapshot, pinned: Bool) -> Self {
        Self(
            path: standardPath(snapshot.repository.workingTreePath),
            displayName: snapshot.repository.displayName,
            branch: branch(of: snapshot.head), pendingPaths: snapshot.workingTree.pendingPathsCount,
            upstream: snapshot.upstreamStatus, isPinned: pinned, isCurrent: true,
            isLinked: snapshot.repository.isLinkedWorktree, error: nil
        )
    }

    static func pending(_ path: String) -> Self {
        unavailable(path: path, branch: nil, pinned: true, linked: false, error: nil)
    }

    static func scan(_ request: WorktreeRequest, with reader: CLIGitReader) async -> (rows: [Self], notice: String?) {
        let inventory = GitWorktreeReader()
        let currentPath = request.repository.map { standardPath($0.workingTreePath) }
        let pins = Set(request.pins)
        let seeds = (currentPath.map { [$0] } ?? []) + request.pins.filter { $0 != currentPath }
        var groups = Set<String>()
        var known = Set<String>()
        var rows: [Self] = []
        var notice: String?

        for path in seeds {
            if Task.isCancelled { break }
            let repo: RepositoryIdentity
            do {
                if path == currentPath, let current = request.repository {
                    repo = current
                } else {
                    repo = try await resolveCheckout(path, with: reader)
                }
            } catch {
                if known.insert(path).inserted {
                    rows.append(unavailable(path: path, branch: nil, pinned: true, linked: false, error: error.localizedDescription))
                }
                continue
            }
            guard groups.insert(repo.commonGitDirPath).inserted else { continue }

            let worktrees: [LocalWorktree]
            do {
                worktrees = try await inventory.list(in: repo)
            } catch {
                notice = "Some linked worktrees could not be listed."
                if known.insert(path).inserted {
                    rows.append(await read(path: path, repo: repo, currentPath: currentPath, pins: pins, fallbackBranch: nil, reader: reader))
                }
                continue
            }
            for worktree in worktrees {
                if Task.isCancelled { break }
                let checkoutPath = standardPath(worktree.path)
                guard known.insert(checkoutPath).inserted else { continue }
                if worktree.isPrunable {
                    rows.append(unavailable(path: checkoutPath, branch: worktree.branch, pinned: pins.contains(checkoutPath),
                                            linked: true, error: "This worktree is no longer available at its registered path."))
                    continue
                }
                do {
                    let checkout = checkoutPath == path ? repo : try await resolveCheckout(checkoutPath, with: reader)
                    rows.append(await read(path: checkoutPath, repo: checkout, currentPath: currentPath, pins: pins,
                                           fallbackBranch: worktree.branch, reader: reader))
                } catch {
                    rows.append(unavailable(path: checkoutPath, branch: worktree.branch, pinned: pins.contains(checkoutPath),
                                            linked: checkoutPath != path, error: error.localizedDescription))
                }
            }
        }

        // The active checkout's live snapshot supersedes the inventory status.
        let ordered = rows.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        return (ordered, notice)
    }

    private static func resolveCheckout(_ path: String, with reader: CLIGitReader) async throws -> RepositoryIdentity {
        let repo = try await reader.resolveRepository(at: URL(fileURLWithPath: path, isDirectory: true))
        guard standardPath(repo.workingTreePath) == path else {
            throw RepositoryOpenError.notAGitRepository(path: path)
        }
        return repo
    }

    private static func read(
        path: String, repo: RepositoryIdentity, currentPath: String?, pins: Set<String>,
        fallbackBranch: String?, reader: CLIGitReader
    ) async -> Self {
        if path == currentPath {
            return Self(path: path, displayName: repo.displayName, branch: fallbackBranch, pendingPaths: nil,
                        upstream: nil, isPinned: pins.contains(path), isCurrent: true, isLinked: repo.isLinkedWorktree, error: nil)
        }
        do {
            let status = try await reader.checkoutStatus(for: repo)
            return Self(path: path, displayName: repo.displayName, branch: branch(of: status.head), pendingPaths: status.pendingPaths,
                        upstream: status.upstream, isPinned: pins.contains(path), isCurrent: false,
                        isLinked: repo.isLinkedWorktree, error: nil)
        } catch {
            return unavailable(path: path, branch: fallbackBranch, pinned: pins.contains(path),
                               linked: repo.isLinkedWorktree, error: error.localizedDescription)
        }
    }

    private static func unavailable(path: String, branch: String?, pinned: Bool, linked: Bool, error: String?) -> Self {
        Self(path: path, displayName: URL(fileURLWithPath: path).lastPathComponent, branch: branch,
             pendingPaths: nil, upstream: nil, isPinned: pinned, isCurrent: false, isLinked: linked, error: error)
    }

    private static func branch(of head: HeadState) -> String {
        switch head {
        case .attached(let branch, _), .unborn(let branch): branch
        case .detached: "Detached HEAD"
        }
    }
}

func standardPath(_ raw: String) -> String {
    URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
}
