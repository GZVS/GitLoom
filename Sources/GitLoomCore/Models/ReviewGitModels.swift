import Foundation

/// Optional read-only inspection operations used by the review workspace.
public protocol GitReviewing: Sendable {
    func patch(for target: PatchTarget, in repository: RepositoryIdentity) async throws -> FilePatch

    func history(
        for target: HistoryTarget,
        in repository: RepositoryIdentity,
        period: ReportingPeriod?
    ) async throws -> [CommitRecord]

    func compare(_ base: ReviewRef, to head: ReviewRef, in repository: RepositoryIdentity) async throws -> RefComparison
}

public enum PatchTarget: Hashable, Sendable {
    case commit(CommitRecord, ChangedFileStat)
    case staged(WorkingTreeEntry)
    case unstaged(WorkingTreeEntry)
}

public enum HistoryTarget: Hashable, Sendable {
    case file(String)
    case fileAtCommit(String, oid: String)
    /// Use an empty string for files at the repository root.
    case folder(String)
    /// Mirrors the activity bucket that includes both root-level paths and the literal `Root files` directory.
    case folderActivityRoot
}

public struct FilePatch: Equatable, Sendable {
    /// Inline diffs larger than this many UTF-8 bytes are omitted.
    public static let byteLimit = 512 * 1024

    public enum Status: Equatable, Sendable {
        case available
        case empty
        case binary
        case tooLarge(limitBytes: Int)
        case unavailable(reason: String)

        public var message: String? {
            switch self {
            case .available: nil
            case .empty: "No differences in this comparison."
            case .binary: "Inline preview is unavailable for binary changes."
            case .tooLarge(let limit): "This diff exceeds the inline preview limit of \(limit / 1024) KB."
            case .unavailable(let reason): reason
            }
        }
    }

    public let text: String
    public let status: Status

    public init(text: String = "", status: Status = .available) {
        self.text = text
        self.status = status
    }
}

public struct ReviewRef: Identifiable, Hashable, Sendable {
    public var id: String { "\(name)@\(oid)" }
    public let name: String
    public let oid: String

    public init(name: String, oid: String) {
        self.name = name
        self.oid = oid
    }
}

public struct RefComparison: Equatable, Sendable {
    public let base: ReviewRef
    public let head: ReviewRef
    public let baseOnly: [CommitRecord]
    public let headOnly: [CommitRecord]
    /// Direct effective difference between the two tip trees, including renames.
    public let files: [ChangedFileStat]
    /// Counts from locally available ancestry. A shallow history may omit shared ancestors.
    public let baseOnlyCount: Int
    public let headOnlyCount: Int
    public let isShallow: Bool

    public var baseHasMore: Bool { baseOnlyCount > baseOnly.count }
    public var headHasMore: Bool { headOnlyCount > headOnly.count }

    public init(
        base: ReviewRef,
        head: ReviewRef,
        baseOnly: [CommitRecord],
        headOnly: [CommitRecord],
        files: [ChangedFileStat],
        baseOnlyCount: Int? = nil,
        headOnlyCount: Int? = nil,
        isShallow: Bool = false
    ) {
        self.base = base
        self.head = head
        self.baseOnly = baseOnly
        self.headOnly = headOnly
        self.files = files
        self.baseOnlyCount = baseOnlyCount ?? baseOnly.count
        self.headOnlyCount = headOnlyCount ?? headOnly.count
        self.isShallow = isShallow
    }
}

public enum GitReviewError: Error, Equatable, LocalizedError, Sendable {
    case invalidPath
    case invalidObjectID
    case outputTooLarge(operation: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath: "Select a path inside the current repository."
        case .invalidObjectID: "Select a valid local commit, branch, or tag."
        case .outputTooLarge(let operation): "\(operation) contains too much data to display. Try narrowing the selection."
        }
    }
}
