import Foundation

/// Builds an immutable, pre-redacted `ImmutableReportPayload` from a frozen `RepositorySnapshot`.
///
/// Privacy redaction happens here before `PDFReportRenderer` ever receives the model, ensuring
/// omitted author names, commit messages, file paths, or repository details cannot leak into
/// rendered PDF text or document metadata.
public struct ReportModelBuilder: Sendable {
    public init() {}

    public static func build(
        from snapshot: RepositorySnapshot,
        graphNodes: [GraphNodeLayout],
        selectedCommitOID: String?,
        options: ReportVisibilityOptions
    ) -> ImmutableReportPayload {
        let repositoryDisplayName = options.effectiveOmitRepositoryName
            ? "Redacted Repository"
            : snapshot.repository.displayName

        let repositoryPath: String? = options.effectiveOmitRepositoryPath
            ? nil
            : snapshot.repository.workingTreePath

        let coverageNote: String? = switch snapshot.folderActivityCoverage {
        case .complete:
            nil
        case .partial(let processedCommits, let totalCommits):
            "Partial folder activity coverage: \(processedCommits) of \(totalCommits) non-merge commits analyzed."
        }

        let unavailableNotices: [String]
        let upstreamSummary: String
        let headSummary: String
        if options.externalSummaryPrivacyMode {
            unavailableNotices = snapshot.unavailableNotices.isEmpty
                ? []
                : ["Some local repository data was unavailable when this report was captured."]
            upstreamSummary = snapshot.upstreamStatus.displayTitle
            headSummary = switch snapshot.head {
            case .unborn: "Branch without commits"
            case .attached: "Local branch"
            case .detached: "Detached HEAD"
            }
        } else {
            unavailableNotices = snapshot.unavailableNotices.map { notice in
                guard options.effectiveOmitRepositoryPath, !snapshot.repository.workingTreePath.isEmpty else {
                    return notice.message
                }
                return notice.message.replacingOccurrences(
                    of: snapshot.repository.workingTreePath,
                    with: "[redacted path]"
                )
            }
            upstreamSummary = "\(snapshot.upstreamStatus.displayTitle) — \(snapshot.upstreamStatus.detailSubtitle)"
            headSummary = snapshot.head.summaryLabel
        }

        let redactedGraphNodes: [GraphNodeLayout]
        let totalGraphCommits: Int
        if options.effectiveIncludeBranchGraph {
            redactedGraphNodes = graphNodes.map { redactNode($0, options: options) }
            totalGraphCommits = max(snapshot.commitsInRangeCount, redactedGraphNodes.count)
        } else {
            redactedGraphNodes = []
            totalGraphCommits = 0
        }

        let redactedFolderActivity: [FolderActivityStat]
        let totalAdditions: Int
        let totalDeletions: Int
        let totalChangedLines: Int
        if options.includeFolderActivitySection {
            if options.effectiveOmitFilePaths {
                redactedFolderActivity = snapshot.folderActivity.enumerated().map { index, stat in
                    FolderActivityStat(
                        folderName: "Group \(index + 1)",
                        additions: stat.additions,
                        deletions: stat.deletions,
                        touchedFilesCount: stat.touchedFilesCount,
                        binaryFilesCount: stat.binaryFilesCount
                    )
                }
            } else {
                redactedFolderActivity = snapshot.folderActivity
            }
            totalAdditions = snapshot.totalFolderAdditions
            totalDeletions = snapshot.totalFolderDeletions
            totalChangedLines = snapshot.totalFolderChangedLines
        } else {
            redactedFolderActivity = []
            totalAdditions = 0
            totalDeletions = 0
            totalChangedLines = 0
        }

        let redactedSelectedCommit: CommitRecord?
        let redactedSelectedCommitDiff: CommitDiffSummary?
        if options.effectiveIncludeSelectedCommit, let selectedCommitOID {
            let rawCommit = snapshot.commits.first(where: { $0.oid == selectedCommitOID })
                ?? graphNodes.first(where: { $0.commit.oid == selectedCommitOID })?.commit
            redactedSelectedCommit = rawCommit.map { redactCommit($0, options: options) }

            if let rawDiff = snapshot.commitDiffs[selectedCommitOID] {
                if options.effectiveOmitFilePaths {
                    redactedSelectedCommitDiff = CommitDiffSummary(
                        commitOID: rawDiff.commitOID,
                        comparison: rawDiff.comparison,
                        files: [],
                        totalAdditions: rawDiff.totalAdditions,
                        totalDeletions: rawDiff.totalDeletions,
                        binaryFilesCount: rawDiff.binaryFilesCount
                    )
                } else {
                    redactedSelectedCommitDiff = rawDiff
                }
            } else {
                redactedSelectedCommitDiff = nil
            }
        } else {
            redactedSelectedCommit = nil
            redactedSelectedCommitDiff = nil
        }

        let redactedWorkingTree: WorkingTreeSummary
        if options.includeWorkingTreeSection {
            if options.effectiveOmitFilePaths {
                redactedWorkingTree = WorkingTreeSummary(
                    observedAt: snapshot.workingTree.observedAt,
                    entries: [],
                    totalAdditions: snapshot.workingTree.totalAdditions,
                    totalDeletions: snapshot.workingTree.totalDeletions
                )
            } else {
                redactedWorkingTree = snapshot.workingTree
            }
        } else {
            redactedWorkingTree = WorkingTreeSummary(
                observedAt: snapshot.workingTree.observedAt,
                entries: [],
                totalAdditions: 0,
                totalDeletions: 0
            )
        }

        return ImmutableReportPayload(
            repositoryDisplayName: repositoryDisplayName,
            repositoryPath: repositoryPath,
            periodLabel: snapshot.period.formattedRangeLabel,
            timeZoneIdentifier: snapshot.period.timeZoneIdentifier,
            capturedAt: snapshot.capturedAt,
            headSummary: headSummary,
            commitsInRangeCount: snapshot.commitsInRangeCount,
            localBranchTipsInRangeCount: snapshot.localBranchTipsInRangeCount,
            mergesInRangeCount: snapshot.mergesInRangeCount,
            pendingPathsCount: snapshot.workingTree.pendingPathsCount,
            upstreamSummary: upstreamSummary,
            coverageNote: coverageNote,
            unavailableNotices: unavailableNotices,
            graphNodes: redactedGraphNodes,
            totalGraphCommits: totalGraphCommits,
            folderActivity: redactedFolderActivity,
            totalAdditions: totalAdditions,
            totalDeletions: totalDeletions,
            totalChangedLines: totalChangedLines,
            selectedCommit: redactedSelectedCommit,
            selectedCommitDiff: redactedSelectedCommitDiff,
            workingTree: redactedWorkingTree,
            options: options
        )
    }

    private static func redactCommit(
        _ commit: CommitRecord,
        options: ReportVisibilityOptions
    ) -> CommitRecord {
        let subject: String
        let body: String
        if options.effectiveOmitCommitMessages {
            subject = commit.isMerge ? "Merge \(commit.shortOID)" : "Commit \(commit.shortOID)"
            body = ""
        } else {
            subject = commit.subject
            body = commit.body
        }

        let authorName = options.effectiveOmitAuthors ? "" : commit.authorName
        let authorEmail = options.effectiveOmitAuthors ? "" : commit.authorEmail
        let committerName = options.effectiveOmitAuthors ? "" : commit.committerName
        let committerEmail = options.effectiveOmitAuthors ? "" : commit.committerEmail

        return CommitRecord(
            oid: commit.oid,
            shortOID: commit.shortOID,
            parentOIDs: commit.parentOIDs,
            unavailableShallowParentOIDs: commit.unavailableShallowParentOIDs,
            isShallowBoundary: commit.isShallowBoundary,
            isMerge: commit.isMerge,
            isTrueRoot: commit.isTrueRoot,
            subject: subject,
            body: body,
            authorName: authorName,
            authorEmail: authorEmail,
            authorDate: commit.authorDate,
            committerName: committerName,
            committerEmail: committerEmail,
            committerDate: commit.committerDate,
            refBadges: commit.refBadges
        )
    }

    private static func redactNode(
        _ node: GraphNodeLayout,
        options: ReportVisibilityOptions
    ) -> GraphNodeLayout {
        let redactedCommit = redactCommit(node.commit, options: options)

        let accessibilitySummary: String
        if options.effectiveOmitAuthors || options.effectiveOmitCommitMessages {
            var parts: [String] = [
                "\(node.glyphShape.legendLabel) \(redactedCommit.shortOID)",
                redactedCommit.subject
            ]
            if !options.effectiveOmitAuthors, !redactedCommit.authorName.isEmpty {
                parts.append("by \(redactedCommit.authorName)")
            }
            if !redactedCommit.refBadges.isEmpty {
                let refs = redactedCommit.refBadges.map(\.name).joined(separator: ", ")
                parts.append("refs: \(refs)")
            }
            accessibilitySummary = parts.joined(separator: ", ")
        } else {
            accessibilitySummary = node.accessibilitySummary
        }

        return GraphNodeLayout(
            commit: redactedCommit,
            rowIndex: node.rowIndex,
            laneIndex: node.laneIndex,
            activePassthroughLanes: node.activePassthroughLanes,
            paletteRole: node.paletteRole,
            glyphShape: node.glyphShape,
            strokeStyle: node.strokeStyle,
            isHead: node.isHead,
            outgoingEdges: node.outgoingEdges,
            accessibilitySummary: accessibilitySummary
        )
    }
}
