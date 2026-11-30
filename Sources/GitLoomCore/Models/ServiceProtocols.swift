import Foundation

/// Typed failures surfaced when opening or scanning a local Git repository.
public enum RepositoryOpenError: Error, Equatable, LocalizedError, Sendable {
    case folderNotFound(path: String)
    case permissionDenied(path: String)
    case notAGitRepository(path: String)
    case gitExecutableUnavailable(details: String)
    case unsupportedPartialClone(details: String)
    case corruptedRepository(details: String)

    public var errorDescription: String? {
        switch self {
        case .folderNotFound(let path):
            return "Folder does not exist: \(path)"
        case .permissionDenied(let path):
            return "Permission denied reading repository folder: \(path)"
        case .notAGitRepository(let path):
            return "This folder is not a Git repository: \(path)"
        case .gitExecutableUnavailable(let details):
            return "Git executable is unavailable: \(details)"
        case .unsupportedPartialClone(let details):
            return "Offline partial clone cannot inspect missing history: \(details)"
        case .corruptedRepository(let details):
            return "Repository metadata could not be read: \(details)"
        }
    }

    public var recoverySuggestionText: String {
        switch self {
        case .folderNotFound:
            return "Choose an existing repository folder or remove the missing entry from Recent Repositories."
        case .permissionDenied:
            return "Re-open the folder using Open Repository… to grant macOS read access."
        case .notAGitRepository:
            return "Select a folder containing a .git directory or linked worktree."
        case .gitExecutableUnavailable:
            return "Install Xcode Command Line Tools or verify /usr/bin/git is executable."
        case .unsupportedPartialClone:
            return "Fetch complete history locally while online, or open a full clone."
        case .corruptedRepository:
            return "Verify the repository with 'git fsck' in Terminal or open another checkout."
        }
    }
}

/// Coalesced observation signal indicating that the active repository may have changed.
public enum RepositoryChangeSignal: Sendable, Equatable {
    case workingTreeChanged
    case gitMetadataChanged
    case manualRefresh
    case appResumed
}

/// Read-only Git inspection boundary used by the workspace and tests.
public protocol GitReading: Sendable {
    func resolveRepository(at url: URL) async throws -> RepositoryIdentity

    func buildSnapshot(
        for repository: RepositoryIdentity,
        sessionID: UUID,
        generation: UInt64,
        period: ReportingPeriod,
        selectedCommitOID: String?,
        maxFullStatCommits: Int?
    ) async throws -> RepositorySnapshot

    func diffSummary(
        for commit: CommitRecord,
        in repository: RepositoryIdentity
    ) async throws -> CommitDiffSummary
}

/// Observes working-tree and Git metadata changes for a single repository.
public protocol RepositoryMonitoring: Sendable {
    func observeChanges(for repository: RepositoryIdentity) -> AsyncStream<RepositoryChangeSignal>
}

/// Computes deterministic graph lanes, shapes, strokes, and boundary continuations.
public protocol GraphLayoutComputing: Sendable {
    func layout(
        commits: [CommitRecord],
        head: HeadState,
        pageIndex: Int,
        pageSize: Int
    ) -> GraphLayoutPage
}

/// Builds immutable pre-redacted report payloads, renders PDF data, and writes atomically to disk.
public protocol ReportPDFProviding: Sendable {
    func buildPayload(
        from snapshot: RepositorySnapshot,
        graphNodes: [GraphNodeLayout],
        selectedCommitOID: String?,
        options: ReportVisibilityOptions
    ) -> ImmutableReportPayload

    func renderPDF(from payload: ImmutableReportPayload) throws -> Data

    func exportPDF(_ data: Data, to destinationURL: URL) throws
}
