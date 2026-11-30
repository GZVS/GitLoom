import Foundation

/// Identifies a local Git working tree or linked worktree opened by GitLoom.
public struct RepositoryIdentity: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { workingTreePath }
    public let workingTreePath: String
    public let gitDirPath: String
    public let commonGitDirPath: String
    public let displayName: String
    public let isLinkedWorktree: Bool
    public let isShallowRepository: Bool

    public init(
        workingTreePath: String,
        gitDirPath: String,
        commonGitDirPath: String,
        displayName: String,
        isLinkedWorktree: Bool,
        isShallowRepository: Bool
    ) {
        self.workingTreePath = workingTreePath
        self.gitDirPath = gitDirPath
        self.commonGitDirPath = commonGitDirPath
        self.displayName = displayName
        self.isLinkedWorktree = isLinkedWorktree
        self.isShallowRepository = isShallowRepository
    }
}

/// Quick presets for selecting a reporting period.
public enum PeriodPreset: String, Sendable, Equatable, CaseIterable, Identifiable {
    case sevenDays = "7 days"
    case fourteenDays = "14 days"
    case thirtyDays = "30 days"
    case custom = "Custom"

    public var id: String { rawValue }

    /// Inclusive calendar day span for fixed presets; nil for `.custom`.
    public var dayCount: Int? {
        switch self {
        case .sevenDays: return 7
        case .fourteenDays: return 14
        case .thirtyDays: return 30
        case .custom: return nil
        }
    }
}

/// Inclusive calendar-date reporting period evaluated in a specific time zone.
/// Commits are included when `startInstant <= committerDate < endExclusiveInstant`.
public struct ReportingPeriod: Sendable, Equatable, Hashable {
    public let startYear: Int
    public let startMonth: Int
    public let startDay: Int
    public let endYear: Int
    public let endMonth: Int
    public let endDay: Int
    public let timeZoneIdentifier: String
    public let preset: PeriodPreset

    public init(
        startYear: Int,
        startMonth: Int,
        startDay: Int,
        endYear: Int,
        endMonth: Int,
        endDay: Int,
        timeZone: TimeZone = .current,
        preset: PeriodPreset = .custom
    ) {
        self.startYear = startYear
        self.startMonth = startMonth
        self.startDay = startDay
        self.endYear = endYear
        self.endMonth = endMonth
        self.endDay = endDay
        self.timeZoneIdentifier = timeZone.identifier
        self.preset = preset
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .current
    }

    private var gregorianCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Midnight at the start of the first calendar day in `timeZone`.
    public var startInstant: Date {
        let components = DateComponents(year: startYear, month: startMonth, day: startDay)
        return gregorianCalendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    /// Midnight at the start of the calendar day immediately after the last day in `timeZone`.
    public var endExclusiveInstant: Date {
        let calendar = gregorianCalendar
        let endComponents = DateComponents(year: endYear, month: endMonth, day: endDay)
        let startOfLastDay = calendar.date(from: endComponents) ?? startInstant
        return calendar.date(byAdding: .day, value: 1, to: startOfLastDay) ?? startOfLastDay.addingTimeInterval(86_400)
    }

    /// Start of the final calendar day (useful for UI date pickers).
    public var endDayStart: Date {
        let components = DateComponents(year: endYear, month: endMonth, day: endDay)
        return gregorianCalendar.date(from: components) ?? startInstant
    }

    /// Evaluates whether a committer timestamp falls inside `[startInstant, endExclusiveInstant)`.
    public func containsCommitterDate(_ date: Date) -> Bool {
        date >= startInstant && date < endExclusiveInstant
    }

    /// Builds a period ending on `referenceDate`'s calendar day in `timeZone`.
    public static func trailing(
        days: Int,
        endingOn referenceDate: Date = Date(),
        timeZone: TimeZone = .current,
        preset: PeriodPreset? = nil
    ) -> ReportingPeriod {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let endDay = calendar.startOfDay(for: referenceDate)
        let startDay = calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: endDay) ?? endDay
        let s = calendar.dateComponents([.year, .month, .day], from: startDay)
        let e = calendar.dateComponents([.year, .month, .day], from: endDay)
        let resolvedPreset: PeriodPreset
        if let preset {
            resolvedPreset = preset
        } else {
            switch days {
            case 7: resolvedPreset = .sevenDays
            case 14: resolvedPreset = .fourteenDays
            case 30: resolvedPreset = .thirtyDays
            default: resolvedPreset = .custom
            }
        }
        return ReportingPeriod(
            startYear: s.year ?? 2026,
            startMonth: s.month ?? 1,
            startDay: s.day ?? 1,
            endYear: e.year ?? 2026,
            endMonth: e.month ?? 1,
            endDay: e.day ?? 1,
            timeZone: timeZone,
            preset: resolvedPreset
        )
    }

    /// Builds a period from two Dates interpreted as calendar days in `timeZone`.
    public static func custom(
        from startDate: Date,
        to endDate: Date,
        timeZone: TimeZone = .current
    ) -> ReportingPeriod {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let sDate = min(startDate, endDate)
        let eDate = max(startDate, endDate)
        let s = calendar.dateComponents([.year, .month, .day], from: sDate)
        let e = calendar.dateComponents([.year, .month, .day], from: eDate)
        return ReportingPeriod(
            startYear: s.year ?? 2026,
            startMonth: s.month ?? 1,
            startDay: s.day ?? 1,
            endYear: e.year ?? 2026,
            endMonth: e.month ?? 1,
            endDay: e.day ?? 1,
            timeZone: timeZone,
            preset: .custom
        )
    }

    /// Human-readable range label using explicit calendar dates and time zone abbreviation.
    public var formattedRangeLabel: String {
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, yyyy"
        let startText = formatter.string(from: startInstant)
        let endText = formatter.string(from: endDayStart)
        let tzAbbr = timeZone.abbreviation(for: endDayStart) ?? timeZone.identifier
        return "\(startText) – \(endText) (\(tzAbbr))"
    }
}

/// Classification of a Git reference badge attached to a commit.
public enum RefKind: String, Sendable, Equatable, Hashable {
    case localBranch
    case remoteTrackingBranch
    case tag
    case head
}

/// A Git branch, tag, or HEAD label pointing to a commit object ID.
public struct RefBadge: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(kind.rawValue):\(fullRefName):\(targetOID)" }
    public let name: String
    public let fullRefName: String
    public let targetOID: String
    public let kind: RefKind
    public let isCurrentHead: Bool

    public init(
        name: String,
        fullRefName: String,
        targetOID: String,
        kind: RefKind,
        isCurrentHead: Bool = false
    ) {
        self.name = name
        self.fullRefName = fullRefName
        self.targetOID = targetOID
        self.kind = kind
        self.isCurrentHead = isCurrentHead
    }
}

/// State of `HEAD` in the inspected working tree or linked worktree.
public enum HeadState: Sendable, Equatable, Hashable {
    case unborn(branchName: String)
    case attached(branchName: String, oid: String)
    case detached(oid: String)

    public var currentOID: String? {
        switch self {
        case .unborn: return nil
        case .attached(_, let oid), .detached(let oid): return oid
        }
    }

    public var summaryLabel: String {
        switch self {
        case .unborn(let branch):
            return "Unborn branch \(branch)"
        case .attached(let branch, let oid):
            return "\(branch) @ \(String(oid.prefix(7)))"
        case .detached(let oid):
            return "Detached HEAD @ \(String(oid.prefix(7)))"
        }
    }
}

/// Comparison of the checked-out branch against its locally cached upstream tracking ref.
public enum UpstreamStatus: Sendable, Equatable, Hashable {
    case inSync(upstreamName: String)
    case ahead(upstreamName: String, count: Int)
    case behind(upstreamName: String, count: Int)
    case diverged(upstreamName: String, ahead: Int, behind: Int)
    case noConfiguredUpstream
    case missingUpstreamRef(upstreamName: String)
    case detachedHead
    case unbornHead

    public var displayTitle: String {
        switch self {
        case .inSync: return "In sync"
        case .ahead(_, let count): return "Ahead by \(count)"
        case .behind(_, let count): return "Behind by \(count)"
        case .diverged(_, let ahead, let behind): return "Diverged (+\(ahead) / -\(behind))"
        case .noConfiguredUpstream: return "No upstream"
        case .missingUpstreamRef: return "Missing upstream ref"
        case .detachedHead: return "Detached HEAD"
        case .unbornHead: return "Unborn HEAD"
        }
    }

    public var detailSubtitle: String {
        switch self {
        case .inSync(let name): return "Matches local \(name)"
        case .ahead(let name, let count): return "\(count) commit\(count == 1 ? "" : "s") ahead of local \(name)"
        case .behind(let name, let count): return "\(count) commit\(count == 1 ? "" : "s") behind local \(name)"
        case .diverged(let name, let ahead, let behind): return "+\(ahead) ahead, \(behind) behind local \(name)"
        case .noConfiguredUpstream: return "No tracking branch configured"
        case .missingUpstreamRef(let name): return "Configured \(name) not present locally"
        case .detachedHead: return "Not on a local branch"
        case .unbornHead: return "History begins at first commit"
        }
    }
}

/// Immutable commit record parsed from Git history.
public struct CommitRecord: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { oid }
    public let oid: String
    public let shortOID: String
    public let parentOIDs: [String]
    public let unavailableShallowParentOIDs: Set<String>
    public let isShallowBoundary: Bool
    public let isMerge: Bool
    public let isTrueRoot: Bool
    public let subject: String
    public let body: String
    public let authorName: String
    public let authorEmail: String
    public let authorDate: Date
    public let committerName: String
    public let committerEmail: String
    public let committerDate: Date
    public let refBadges: [RefBadge]

    public init(
        oid: String,
        shortOID: String? = nil,
        parentOIDs: [String],
        unavailableShallowParentOIDs: Set<String> = [],
        isShallowBoundary: Bool = false,
        isMerge: Bool? = nil,
        isTrueRoot: Bool? = nil,
        subject: String,
        body: String = "",
        authorName: String,
        authorEmail: String,
        authorDate: Date,
        committerName: String,
        committerEmail: String,
        committerDate: Date,
        refBadges: [RefBadge] = []
    ) {
        self.oid = oid
        self.shortOID = shortOID ?? String(oid.prefix(7))
        self.parentOIDs = parentOIDs
        self.unavailableShallowParentOIDs = unavailableShallowParentOIDs
        self.isShallowBoundary = isShallowBoundary
        self.isMerge = isMerge ?? (parentOIDs.count >= 2)
        self.isTrueRoot = isTrueRoot ?? (parentOIDs.isEmpty && !isShallowBoundary)
        self.subject = subject
        self.body = body
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.authorDate = authorDate
        self.committerName = committerName
        self.committerEmail = committerEmail
        self.committerDate = committerDate
        self.refBadges = refBadges
    }
}

/// Identifies the baseline used when inspecting or computing diffs for a commit.
public enum ComparisonBasis: Sendable, Equatable, Hashable {
    case parent(oid: String)
    case firstParentOfMerge(oid: String, totalParents: Int)
    case rootEmptyTree
    case unavailableShallowParent(oid: String)

    public var descriptionLabel: String {
        switch self {
        case .parent(let oid):
            return "Compared with parent \(String(oid.prefix(7)))"
        case .firstParentOfMerge(let oid, let totalParents):
            return "First-parent comparison against \(String(oid.prefix(7))) (merge of \(totalParents) parents)"
        case .rootEmptyTree:
            return "Root commit (compared with empty tree)"
        case .unavailableShallowParent(let oid):
            return "Comparison unavailable (shallow clone missing parent \(String(oid.prefix(7))))"
        }
    }
}

/// Kind of change observed in a commit diff.
public enum FileChangeKind: String, Sendable, Equatable, Hashable {
    case added
    case modified
    case deleted
    case renamed
    case copied
    case typeChanged
    case unmerged
}

/// Per-file diff statistics within a single commit.
public struct ChangedFileStat: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(changeKind.rawValue):\(previousPath ?? "")->\(path)" }
    public let path: String
    public let previousPath: String?
    public let changeKind: FileChangeKind
    public let isBinary: Bool
    public let additions: Int?
    public let deletions: Int?
    public let folderBucket: String

    public init(
        path: String,
        previousPath: String? = nil,
        changeKind: FileChangeKind = .modified,
        isBinary: Bool = false,
        additions: Int? = nil,
        deletions: Int? = nil,
        folderBucket: String? = nil
    ) {
        self.path = path
        self.previousPath = previousPath
        self.changeKind = changeKind
        self.isBinary = isBinary
        self.additions = isBinary ? nil : additions
        self.deletions = isBinary ? nil : deletions
        self.folderBucket = folderBucket ?? Self.deriveFolderBucket(for: path)
    }

    /// Computes the first path component or `"Root files"` when the file resides at the repo root.
    public static func deriveFolderBucket(for path: String) -> String {
        if let slashIndex = path.firstIndex(of: "/") {
            let prefix = String(path[..<slashIndex])
            return prefix.isEmpty ? "Root files" : prefix
        }
        return "Root files"
    }
}

/// Full diff summary for a single commit relative to its `ComparisonBasis`.
public struct CommitDiffSummary: Sendable, Equatable, Hashable {
    public let commitOID: String
    public let comparison: ComparisonBasis
    public let files: [ChangedFileStat]
    public let totalAdditions: Int
    public let totalDeletions: Int
    public let binaryFilesCount: Int

    public init(
        commitOID: String,
        comparison: ComparisonBasis,
        files: [ChangedFileStat],
        totalAdditions: Int? = nil,
        totalDeletions: Int? = nil,
        binaryFilesCount: Int? = nil
    ) {
        self.commitOID = commitOID
        self.comparison = comparison
        self.files = files
        self.totalAdditions = totalAdditions ?? files.compactMap(\.additions).reduce(0, +)
        self.totalDeletions = totalDeletions ?? files.compactMap(\.deletions).reduce(0, +)
        self.binaryFilesCount = binaryFilesCount ?? files.filter(\.isBinary).count
    }
}

/// Aggregated non-merge line churn grouped by top-level directory (or `"Root files"`).
public struct FolderActivityStat: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { folderName }
    public let folderName: String
    public let additions: Int
    public let deletions: Int
    public let totalChangedLines: Int
    public let touchedFilesCount: Int
    public let binaryFilesCount: Int

    public init(
        folderName: String,
        additions: Int,
        deletions: Int,
        touchedFilesCount: Int,
        binaryFilesCount: Int = 0
    ) {
        self.folderName = folderName
        self.additions = additions
        self.deletions = deletions
        self.totalChangedLines = additions + deletions
        self.touchedFilesCount = touchedFilesCount
        self.binaryFilesCount = binaryFilesCount
    }
}

/// Single working-tree entry parsed from `git status --porcelain=v2 -z`.
public struct WorkingTreeEntry: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(originalPath ?? "")->\(path)" }
    public let path: String
    public let originalPath: String?
    public let isStaged: Bool
    public let isUnstaged: Bool
    public let isUntracked: Bool
    public let isConflicted: Bool
    public let stagedStatusCode: Character
    public let unstagedStatusCode: Character
    public let isBinary: Bool
    public let additions: Int?
    public let deletions: Int?

    public init(
        path: String,
        originalPath: String? = nil,
        isStaged: Bool,
        isUnstaged: Bool,
        isUntracked: Bool,
        isConflicted: Bool,
        stagedStatusCode: Character = ".",
        unstagedStatusCode: Character = ".",
        isBinary: Bool = false,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.path = path
        self.originalPath = originalPath
        self.isStaged = isStaged
        self.isUnstaged = isUnstaged
        self.isUntracked = isUntracked
        self.isConflicted = isConflicted
        self.stagedStatusCode = stagedStatusCode
        self.unstagedStatusCode = unstagedStatusCode
        self.isBinary = isBinary
        self.additions = isBinary ? nil : additions
        self.deletions = isBinary ? nil : deletions
    }
}

/// Point-in-time working-tree status summary.
public struct WorkingTreeSummary: Sendable, Equatable, Hashable {
    public let observedAt: Date
    public let entries: [WorkingTreeEntry]
    public let pendingPathsCount: Int
    public let stagedCount: Int
    public let unstagedCount: Int
    public let untrackedCount: Int
    public let conflictedCount: Int
    public let totalAdditions: Int
    public let totalDeletions: Int
    public let isClean: Bool

    public init(
        observedAt: Date,
        entries: [WorkingTreeEntry],
        totalAdditions: Int? = nil,
        totalDeletions: Int? = nil
    ) {
        self.observedAt = observedAt
        self.entries = entries
        self.pendingPathsCount = entries.count
        self.stagedCount = entries.filter(\.isStaged).count
        self.unstagedCount = entries.filter(\.isUnstaged).count
        self.untrackedCount = entries.filter(\.isUntracked).count
        self.conflictedCount = entries.filter(\.isConflicted).count
        self.totalAdditions = totalAdditions ?? entries.compactMap(\.additions).reduce(0, +)
        self.totalDeletions = totalDeletions ?? entries.compactMap(\.deletions).reduce(0, +)
        self.isClean = entries.isEmpty
    }
}

/// Indicates whether expensive aggregate folder statistics cover all included commits or a subset.
public enum CalculationCoverage: Sendable, Equatable, Hashable {
    case complete
    case partial(processedCommits: Int, totalCommits: Int)

    public var isComplete: Bool {
        if case .complete = self { return true }
        return false
    }
}

/// Non-fatal explanatory notice surfaced in UI and PDF reports (e.g., shallow boundary or partial coverage).
public struct UnavailableNotice: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(code):\(message)" }
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Immutable, generation-stamped snapshot published atomically to the UI and PDF builder.
public struct RepositorySnapshot: Sendable, Equatable {
    public let sessionID: UUID
    public let generation: UInt64
    public let capturedAt: Date
    public let repository: RepositoryIdentity
    public let period: ReportingPeriod
    public let head: HeadState
    public let upstreamStatus: UpstreamStatus
    public let localBranchTips: [RefBadge]
    public let localBranchTipsInRangeCount: Int
    public let tags: [RefBadge]
    public let commits: [CommitRecord]
    public let commitsInRangeCount: Int
    public let mergesInRangeCount: Int
    public let latestCommitDate: Date?
    public let folderActivity: [FolderActivityStat]
    public let totalFolderAdditions: Int
    public let totalFolderDeletions: Int
    public let totalFolderChangedLines: Int
    public let folderActivityCoverage: CalculationCoverage
    public let workingTree: WorkingTreeSummary
    public let commitDiffs: [String: CommitDiffSummary]
    public let unavailableNotices: [UnavailableNotice]

    public init(
        sessionID: UUID,
        generation: UInt64,
        capturedAt: Date,
        repository: RepositoryIdentity,
        period: ReportingPeriod,
        head: HeadState,
        upstreamStatus: UpstreamStatus,
        localBranchTips: [RefBadge],
        localBranchTipsInRangeCount: Int,
        tags: [RefBadge],
        commits: [CommitRecord],
        commitsInRangeCount: Int? = nil,
        mergesInRangeCount: Int? = nil,
        latestCommitDate: Date? = nil,
        folderActivity: [FolderActivityStat],
        totalFolderAdditions: Int? = nil,
        totalFolderDeletions: Int? = nil,
        totalFolderChangedLines: Int? = nil,
        folderActivityCoverage: CalculationCoverage = .complete,
        workingTree: WorkingTreeSummary,
        commitDiffs: [String: CommitDiffSummary] = [:],
        unavailableNotices: [UnavailableNotice] = []
    ) {
        self.sessionID = sessionID
        self.generation = generation
        self.capturedAt = capturedAt
        self.repository = repository
        self.period = period
        self.head = head
        self.upstreamStatus = upstreamStatus
        self.localBranchTips = localBranchTips
        self.localBranchTipsInRangeCount = localBranchTipsInRangeCount
        self.tags = tags
        self.commits = commits
        self.commitsInRangeCount = commitsInRangeCount ?? commits.count
        self.mergesInRangeCount = mergesInRangeCount ?? commits.filter(\.isMerge).count
        self.latestCommitDate = latestCommitDate ?? commits.map(\.committerDate).max()
        self.folderActivity = folderActivity
        let additions = totalFolderAdditions ?? folderActivity.reduce(0) { $0 + $1.additions }
        let deletions = totalFolderDeletions ?? folderActivity.reduce(0) { $0 + $1.deletions }
        self.totalFolderAdditions = additions
        self.totalFolderDeletions = deletions
        self.totalFolderChangedLines = totalFolderChangedLines ?? (additions + deletions)
        self.folderActivityCoverage = folderActivityCoverage
        self.workingTree = workingTree
        self.commitDiffs = commitDiffs
        self.unavailableNotices = unavailableNotices
    }
}
