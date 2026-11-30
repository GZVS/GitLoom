import Foundation

/// Visibility and privacy toggles governing PDF report generation.
public struct ReportVisibilityOptions: Codable, Sendable, Equatable, Hashable {
    public var includeSummarySection: Bool
    public var includeBranchGraphSection: Bool
    public var includeFolderActivitySection: Bool
    public var includeSelectedCommitSection: Bool
    public var includeWorkingTreeSection: Bool

    /// When true, omits author names, file paths, and commit messages from both PDF content and metadata.
    public var summaryOnlyPrivacyMode: Bool
    public var omitAuthorNames: Bool
    public var omitRepositoryName: Bool
    public var omitFilePaths: Bool
    public var omitCommitMessages: Bool
    /// Shares aggregate activity without repository, ref, or commit identifiers.
    public var externalSummaryPrivacyMode: Bool

    public init(
        includeSummarySection: Bool = true,
        includeBranchGraphSection: Bool = true,
        includeFolderActivitySection: Bool = true,
        includeSelectedCommitSection: Bool = true,
        includeWorkingTreeSection: Bool = true,
        summaryOnlyPrivacyMode: Bool = false,
        omitAuthorNames: Bool = false,
        omitRepositoryName: Bool = false,
        omitFilePaths: Bool = false,
        omitCommitMessages: Bool = false,
        externalSummaryPrivacyMode: Bool = false
    ) {
        self.includeSummarySection = includeSummarySection
        self.includeBranchGraphSection = includeBranchGraphSection
        self.includeFolderActivitySection = includeFolderActivitySection
        self.includeSelectedCommitSection = includeSelectedCommitSection
        self.includeWorkingTreeSection = includeWorkingTreeSection
        self.summaryOnlyPrivacyMode = summaryOnlyPrivacyMode
        self.omitAuthorNames = omitAuthorNames
        self.omitRepositoryName = omitRepositoryName
        self.omitFilePaths = omitFilePaths
        self.omitCommitMessages = omitCommitMessages
        self.externalSummaryPrivacyMode = externalSummaryPrivacyMode
    }

    public static let externalSummary = Self(
        includeBranchGraphSection: false,
        includeSelectedCommitSection: false,
        externalSummaryPrivacyMode: true
    )

    public var effectiveIncludeBranchGraph: Bool { includeBranchGraphSection && !externalSummaryPrivacyMode }
    public var effectiveIncludeSelectedCommit: Bool { includeSelectedCommitSection && !externalSummaryPrivacyMode }
    public var effectiveOmitAuthors: Bool { summaryOnlyPrivacyMode || externalSummaryPrivacyMode || omitAuthorNames }
    public var effectiveOmitFilePaths: Bool { summaryOnlyPrivacyMode || externalSummaryPrivacyMode || omitFilePaths }
    public var effectiveOmitCommitMessages: Bool { summaryOnlyPrivacyMode || externalSummaryPrivacyMode || omitCommitMessages }
    public var effectiveOmitRepositoryName: Bool { externalSummaryPrivacyMode || omitRepositoryName }
    public var effectiveOmitRepositoryPath: Bool { summaryOnlyPrivacyMode || effectiveOmitRepositoryName }
}

/// Immutable, pre-redacted payload consumed by `PDFReportRenderer`.
public struct ImmutableReportPayload: Sendable, Equatable {
    public let repositoryDisplayName: String
    public let repositoryPath: String?
    public let periodLabel: String
    public let timeZoneIdentifier: String
    public let capturedAt: Date
    public let headSummary: String
    public let commitsInRangeCount: Int
    public let localBranchTipsInRangeCount: Int
    public let mergesInRangeCount: Int
    public let pendingPathsCount: Int
    public let upstreamSummary: String
    public let coverageNote: String?
    public let unavailableNotices: [String]
    public let graphNodes: [GraphNodeLayout]
    public let totalGraphCommits: Int
    public let folderActivity: [FolderActivityStat]
    public let totalAdditions: Int
    public let totalDeletions: Int
    public let totalChangedLines: Int
    public let selectedCommit: CommitRecord?
    public let selectedCommitDiff: CommitDiffSummary?
    public let workingTree: WorkingTreeSummary
    public let options: ReportVisibilityOptions

    public init(
        repositoryDisplayName: String,
        repositoryPath: String?,
        periodLabel: String,
        timeZoneIdentifier: String,
        capturedAt: Date,
        headSummary: String,
        commitsInRangeCount: Int,
        localBranchTipsInRangeCount: Int,
        mergesInRangeCount: Int,
        pendingPathsCount: Int,
        upstreamSummary: String,
        coverageNote: String? = nil,
        unavailableNotices: [String] = [],
        graphNodes: [GraphNodeLayout],
        totalGraphCommits: Int,
        folderActivity: [FolderActivityStat],
        totalAdditions: Int,
        totalDeletions: Int,
        totalChangedLines: Int,
        selectedCommit: CommitRecord?,
        selectedCommitDiff: CommitDiffSummary?,
        workingTree: WorkingTreeSummary,
        options: ReportVisibilityOptions
    ) {
        self.repositoryDisplayName = repositoryDisplayName
        self.repositoryPath = repositoryPath
        self.periodLabel = periodLabel
        self.timeZoneIdentifier = timeZoneIdentifier
        self.capturedAt = capturedAt
        self.headSummary = headSummary
        self.commitsInRangeCount = commitsInRangeCount
        self.localBranchTipsInRangeCount = localBranchTipsInRangeCount
        self.mergesInRangeCount = mergesInRangeCount
        self.pendingPathsCount = pendingPathsCount
        self.upstreamSummary = upstreamSummary
        self.coverageNote = coverageNote
        self.unavailableNotices = unavailableNotices
        self.graphNodes = graphNodes
        self.totalGraphCommits = totalGraphCommits
        self.folderActivity = folderActivity
        self.totalAdditions = totalAdditions
        self.totalDeletions = totalDeletions
        self.totalChangedLines = totalChangedLines
        self.selectedCommit = selectedCommit
        self.selectedCommitDiff = selectedCommitDiff
        self.workingTree = workingTree
        self.options = options
    }
}
