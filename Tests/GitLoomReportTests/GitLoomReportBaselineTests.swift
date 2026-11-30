import Foundation
import PDFKit
import XCTest
@testable import GitLoomCore

final class GitLoomReportTests: XCTestCase {
    private let service = PDFReportService()

    // MARK: - GL-07: Pre-Render Privacy Redaction, Full Report & Section Toggles

    func testReportOptionsSummaryOnlyPrivacyFlags() {
        let options = ReportVisibilityOptions(summaryOnlyPrivacyMode: true)
        XCTAssertTrue(options.effectiveOmitAuthors)
        XCTAssertTrue(options.effectiveOmitFilePaths)
        XCTAssertTrue(options.effectiveOmitCommitMessages)
        XCTAssertTrue(options.effectiveOmitRepositoryPath)
        XCTAssertFalse(options.effectiveOmitRepositoryName)
    }

    func testFullAtlasNotesReportContainsExpectedMetricsAndMetadataHygiene() throws {
        let fixture = makeAtlasNotesFixture()
        let options = ReportVisibilityOptions()
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: options
        )

        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        XCTAssertGreaterThanOrEqual(pdfDoc.pageCount, 1)
        XCTAssertEqual(pdfDoc.page(at: 0)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 612, height: 792))

        let text = extractAllText(from: pdfDoc)
        XCTAssertTrue(text.contains("atlas-notes"))
        XCTAssertTrue(text.contains("9"))
        XCTAssertTrue(text.contains("Local branch tips in range"))
        XCTAssertTrue(text.contains("3"))
        XCTAssertTrue(text.contains("Core"))
        XCTAssertTrue(text.contains("288"))
        XCTAssertTrue(text.contains("Restore the last open notebook"))
        XCTAssertTrue(text.contains("Elena Vance"))
        XCTAssertTrue(text.contains("NotebookRestore.swift"))
        XCTAssertTrue(text.contains("MainWindow.swift"))
        XCTAssertTrue(text.contains("Page 1 of \(pdfDoc.pageCount)"))

        let attrs = pdfDoc.documentAttributes ?? [:]
        XCTAssertEqual(attrs[PDFDocumentAttribute.creatorAttribute] as? String, "GitLoom")
        XCTAssertEqual(attrs[PDFDocumentAttribute.titleAttribute] as? String, "GitLoom Snapshot — atlas-notes")
        XCTAssertNil(attrs[PDFDocumentAttribute.authorAttribute])
        XCTAssertNil(attrs[PDFDocumentAttribute.subjectAttribute])
        XCTAssertNil(attrs[PDFDocumentAttribute.keywordsAttribute])
    }

    func testSummaryOnlyPrivacyModeScrubsSensitiveFieldsFromPayloadPDFTextAndMetadata() throws {
        let fixture = makeAtlasNotesFixture()
        let options = ReportVisibilityOptions(summaryOnlyPrivacyMode: true)
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: options
        )

        // Verify pre-render redaction on ImmutableReportPayload
        XCTAssertEqual(payload.repositoryDisplayName, "atlas-notes")
        XCTAssertNil(payload.repositoryPath)
        XCTAssertEqual(payload.pendingPathsCount, 2)
        XCTAssertTrue(payload.workingTree.entries.isEmpty)
        XCTAssertEqual(payload.workingTree.totalAdditions, 22)
        XCTAssertEqual(payload.workingTree.totalDeletions, 7)
        XCTAssertEqual(payload.selectedCommitDiff?.files, [])
        XCTAssertEqual(payload.selectedCommitDiff?.totalAdditions, 39)
        XCTAssertEqual(payload.selectedCommitDiff?.totalDeletions, 8)
        XCTAssertEqual(payload.folderActivity.map(\.folderName), ["Group 1", "Group 2", "Group 3", "Group 4"])

        for node in payload.graphNodes {
            XCTAssertEqual(node.commit.authorName, "")
            XCTAssertEqual(node.commit.authorEmail, "")
            XCTAssertEqual(node.commit.committerName, "")
            XCTAssertEqual(node.commit.committerEmail, "")
            XCTAssertEqual(node.commit.body, "")
            XCTAssertFalse(node.commit.subject.contains("Restore the last open notebook"))
            XCTAssertFalse(node.accessibilitySummary.contains("Elena Vance"))
            XCTAssertFalse(node.accessibilitySummary.contains("Restore the last open notebook"))
        }

        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        let text = extractAllText(from: pdfDoc)

        // Aggregate summary counts remain visible
        XCTAssertTrue(text.contains("9"))
        XCTAssertTrue(text.contains("Local branch tips in range"))
        XCTAssertTrue(text.contains("3"))
        XCTAssertTrue(text.contains("288"))
        XCTAssertTrue(text.contains("Group 1"))

        // Sensitive details are absent across all pages
        let forbiddenStrings = [
            "Elena Vance",
            "elena@atlas.dev",
            "Marcus Reed",
            "marcus@atlas.dev",
            "Restore the last open notebook",
            "NotebookRestore.swift",
            "MainWindow.swift",
            "DraftNotes.md",
            "Core",
            "/tmp/repos/atlas-notes"
        ]
        for forbidden in forbiddenStrings {
            XCTAssertFalse(text.contains(forbidden), "PDF body unexpectedly leaked '\(forbidden)'")
        }

        // Metadata hygiene
        let attrs = pdfDoc.documentAttributes ?? [:]
        XCTAssertEqual(attrs[PDFDocumentAttribute.creatorAttribute] as? String, "GitLoom")
        XCTAssertNil(attrs[PDFDocumentAttribute.authorAttribute])
        XCTAssertNil(attrs[PDFDocumentAttribute.subjectAttribute])
        XCTAssertNil(attrs[PDFDocumentAttribute.keywordsAttribute])
        let metadataDump = attrs.values.map { "\($0)" }.joined(separator: " ")
        for forbidden in forbiddenStrings {
            XCTAssertFalse(metadataDump.contains(forbidden), "PDF metadata unexpectedly leaked '\(forbidden)'")
        }
    }

    func testOmitRepositoryNameRedactsTitleAndBanner() throws {
        let fixture = makeAtlasNotesFixture()
        let options = ReportVisibilityOptions(omitRepositoryName: true)
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: options
        )

        XCTAssertEqual(payload.repositoryDisplayName, "Redacted Repository")
        XCTAssertNil(payload.repositoryPath)

        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        let text = extractAllText(from: pdfDoc)
        XCTAssertTrue(text.contains("Redacted Repository"))
        XCTAssertFalse(text.contains("atlas-notes"))

        let title = pdfDoc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        XCTAssertEqual(title, "GitLoom Repository Activity Report")
    }

    func testExternalSummaryRemovesRepositoryRefAndCommitIdentifiersBeforeRendering() throws {
        let diagnostic = UnavailableNotice(code: "test", message: "Private diagnostic mentions secret-abcd987 and /tmp/private.")
        let fixture = makeAtlasNotesFixture(unavailableNotices: [diagnostic])
        var options = ReportVisibilityOptions.externalSummary
        options.includeBranchGraphSection = true
        options.includeSelectedCommitSection = true
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: options
        )

        XCTAssertEqual(payload.repositoryDisplayName, "Redacted Repository")
        XCTAssertNil(payload.repositoryPath)
        XCTAssertEqual(payload.headSummary, "Local branch")
        XCTAssertEqual(payload.upstreamSummary, "In sync")
        XCTAssertTrue(payload.graphNodes.isEmpty)
        XCTAssertNil(payload.selectedCommit)
        XCTAssertNil(payload.selectedCommitDiff)
        XCTAssertTrue(payload.workingTree.entries.isEmpty)
        XCTAssertEqual(payload.commitsInRangeCount, 9)
        XCTAssertEqual(payload.localBranchTipsInRangeCount, 3)
        XCTAssertEqual(payload.mergesInRangeCount, 2)
        XCTAssertEqual(payload.pendingPathsCount, 2)
        XCTAssertEqual(payload.totalChangedLines, 288)

        let pdfDoc = try XCTUnwrap(PDFDocument(data: service.renderPDF(from: payload)))
        let text = extractAllText(from: pdfDoc)
        XCTAssertTrue(text.contains("Local branch tips in range"))
        XCTAssertTrue(text.contains("288 changed lines"))
        XCTAssertTrue(text.contains("2 pending paths"))
        XCTAssertTrue(text.contains("Some local repository data was unavailable"))
        XCTAssertFalse(text.contains("Branch Graph"))
        XCTAssertFalse(text.contains("Selected Commit & Changed Files"))
        XCTAssertEqual(pdfDoc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "GitLoom Repository Activity Report")

        let forbiddenStrings = [
            "atlas-notes", "feat/search", "docs/onboarding", "origin/main", "atlas-internal-1.4",
            "Elena Vance", "elena@atlas.dev", "Restore the last open notebook", "NotebookRestore.swift",
            "DraftNotes.md", "secret-abcd987", "/tmp/private"
        ] + fixture.snapshot.commits.flatMap { [$0.oid, $0.shortOID] }
        let metadata = (pdfDoc.documentAttributes ?? [:]).values.map { String(describing: $0) }.joined(separator: " ")
        let representations = [String(describing: payload), text, metadata]
        for forbidden in forbiddenStrings {
            XCTAssertFalse(representations.contains(where: { $0.contains(forbidden) }), "Leaked '\(forbidden)'")
        }
    }

    func testSectionVisibilityTogglesRemoveDisabledSections() throws {
        let fixture = makeAtlasNotesFixture()
        let options = ReportVisibilityOptions(
            includeSummarySection: false,
            includeBranchGraphSection: false,
            includeFolderActivitySection: true,
            includeSelectedCommitSection: false,
            includeWorkingTreeSection: false
        )
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: options
        )

        XCTAssertTrue(payload.graphNodes.isEmpty)
        XCTAssertNil(payload.selectedCommit)
        XCTAssertNil(payload.selectedCommitDiff)
        XCTAssertTrue(payload.workingTree.entries.isEmpty)

        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        let text = extractAllText(from: pdfDoc)

        XCTAssertTrue(text.contains("Folder Activity"))
        XCTAssertTrue(text.contains("288"))

        XCTAssertFalse(text.contains("Local branch tips in range"))
        XCTAssertFalse(text.contains("Circle = Commit"))
        XCTAssertFalse(text.contains("Selected Commit & Changed Files"))
        XCTAssertFalse(text.contains("Working Tree Status"))
        XCTAssertFalse(text.contains("NotebookRestore.swift"))
    }

    // MARK: - GL-08: Empty History, Pagination, Long/Unicode Paths, Atomic Error-Safe Export

    func testEmptyHistorySnapshotRendersCleanEmptyState() throws {
        let period = ReportingPeriod(
            startYear: 2026,
            startMonth: 11,
            startDay: 23,
            endYear: 2026,
            endMonth: 11,
            endDay: 29,
            timeZone: TimeZone(identifier: "America/New_York") ?? .current,
            preset: .sevenDays
        )
        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/repos/empty-repo",
            gitDirPath: "/tmp/repos/empty-repo/.git",
            commonGitDirPath: "/tmp/repos/empty-repo/.git",
            displayName: "empty-repo",
            isLinkedWorktree: false,
            isShallowRepository: false
        )
        let snapshot = RepositorySnapshot(
            sessionID: UUID(),
            generation: 1,
            capturedAt: period.endDayStart,
            repository: repo,
            period: period,
            head: .unborn(branchName: "main"),
            upstreamStatus: .unbornHead,
            localBranchTips: [],
            localBranchTipsInRangeCount: 0,
            tags: [],
            commits: [],
            commitsInRangeCount: 0,
            mergesInRangeCount: 0,
            folderActivity: [],
            workingTree: WorkingTreeSummary(
                observedAt: period.endDayStart,
                entries: [
                    WorkingTreeEntry(
                        path: "README.md",
                        isStaged: false,
                        isUnstaged: false,
                        isUntracked: true,
                        isConflicted: false
                    )
                ]
            )
        )

        let payload = service.buildPayload(
            from: snapshot,
            graphNodes: [],
            selectedCommitOID: nil,
            options: ReportVisibilityOptions()
        )
        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        let text = extractAllText(from: pdfDoc)

        XCTAssertTrue(text.contains("empty-repo"))
        XCTAssertTrue(text.contains("No commits in selected period — history begins at the first commit."))
        XCTAssertTrue(text.contains("README.md"))
        XCTAssertTrue(text.contains("Page 1 of \(pdfDoc.pageCount)"))
    }

    func testLargeHistoryPaginationWithLongUnbrokenAndUnicodePaths() throws {
        let tz = TimeZone(identifier: "UTC") ?? .current
        let period = ReportingPeriod(
            startYear: 2026,
            startMonth: 11,
            startDay: 1,
            endYear: 2026,
            endMonth: 11,
            endDay: 30,
            timeZone: tz,
            preset: .thirtyDays
        )
        let baseDate = period.startInstant.addingTimeInterval(3600)

        var commits: [CommitRecord] = []
        var graphNodes: [GraphNodeLayout] = []
        for index in 0..<120 {
            let oid = String(format: "%040x", index + 1)
            let parentOIDs = index < 119 ? [String(format: "%040x", index + 2)] : []
            let commit = CommitRecord(
                oid: oid,
                parentOIDs: parentOIDs,
                subject: "Commit #\(index + 1): implement incremental pagination segment",
                authorName: "Dev \(index % 4)",
                authorEmail: "dev\(index % 4)@example.com",
                authorDate: baseDate.addingTimeInterval(Double(120 - index) * 600),
                committerName: "Dev \(index % 4)",
                committerEmail: "dev\(index % 4)@example.com",
                committerDate: baseDate.addingTimeInterval(Double(120 - index) * 600),
                refBadges: index == 0 ? [RefBadge(name: "main", fullRefName: "refs/heads/main", targetOID: oid, kind: .localBranch, isCurrentHead: true)] : []
            )
            commits.append(commit)

            let edges: [GraphEdgeSegment] = parentOIDs.map { p in
                GraphEdgeSegment(
                    fromCommitOID: oid,
                    toCommitOID: p,
                    fromLane: 0,
                    toLane: 0,
                    isMergeSecondaryEdge: false,
                    paletteRole: .mint,
                    strokeStyle: .solid
                )
            }
            graphNodes.append(
                GraphNodeLayout(
                    commit: commit,
                    rowIndex: index,
                    laneIndex: 0,
                    activePassthroughLanes: [],
                    paletteRole: .mint,
                    glyphShape: index == 0 ? .hexagon : .circle,
                    strokeStyle: .solid,
                    isHead: index == 0,
                    outgoingEdges: edges,
                    accessibilitySummary: "\(commit.shortOID) \(commit.subject)"
                )
            )
        }

        let longUnbrokenPath = "Sources/DeeplyNestedModule/" + String(repeating: "very_long_segment_", count: 9) + "File.swift"
        XCTAssertGreaterThanOrEqual(longUnbrokenPath.count, 180)
        let unicodePath = "日本語/ファイル名_🚀_テスト.swift"

        var files: [ChangedFileStat] = [
            ChangedFileStat(path: longUnbrokenPath, changeKind: .modified, additions: 42, deletions: 11),
            ChangedFileStat(path: unicodePath, changeKind: .added, additions: 19, deletions: 0)
        ]
        for idx in 2..<80 {
            files.append(ChangedFileStat(path: "Sources/Module\(idx)/Component\(idx).swift", changeKind: .modified, additions: idx, deletions: 1))
        }

        let headOID = commits[0].oid
        let diff = CommitDiffSummary(
            commitOID: headOID,
            comparison: .parent(oid: commits[1].oid),
            files: files
        )

        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/repos/large-repo",
            gitDirPath: "/tmp/repos/large-repo/.git",
            commonGitDirPath: "/tmp/repos/large-repo/.git",
            displayName: "large-repo",
            isLinkedWorktree: false,
            isShallowRepository: false
        )
        let snapshot = RepositorySnapshot(
            sessionID: UUID(),
            generation: 1,
            capturedAt: period.endDayStart,
            repository: repo,
            period: period,
            head: .attached(branchName: "main", oid: headOID),
            upstreamStatus: .inSync(upstreamName: "origin/main"),
            localBranchTips: [RefBadge(name: "main", fullRefName: "refs/heads/main", targetOID: headOID, kind: .localBranch, isCurrentHead: true)],
            localBranchTipsInRangeCount: 1,
            tags: [],
            commits: commits,
            folderActivity: [FolderActivityStat(folderName: "Sources", additions: 3000, deletions: 400, touchedFilesCount: 80)],
            workingTree: WorkingTreeSummary(observedAt: period.endDayStart, entries: []),
            commitDiffs: [headOID: diff]
        )

        let payload = service.buildPayload(
            from: snapshot,
            graphNodes: graphNodes,
            selectedCommitOID: headOID,
            options: ReportVisibilityOptions()
        )
        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))

        XCTAssertGreaterThan(pdfDoc.pageCount, 2)

        let allText = extractAllText(from: pdfDoc)
        XCTAssertTrue(allText.contains("Branch Graph (continued)"))
        XCTAssertTrue(allText.contains("Selected Commit Files (continued)"))
        let unwrappedText = allText
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        XCTAssertTrue(unwrappedText.contains(unicodePath))
        XCTAssertTrue(allText.contains("日本語/ファイル名_"))
        XCTAssertTrue(allText.contains("🚀"))
        XCTAssertTrue(allText.contains("テスト.swift"))
        XCTAssertTrue(unwrappedText.contains(longUnbrokenPath))

        for pageIndex in 0..<pdfDoc.pageCount {
            let pageText = pdfDoc.page(at: pageIndex)?.string ?? ""
            XCTAssertTrue(
                pageText.contains("Page \(pageIndex + 1) of \(pdfDoc.pageCount)"),
                "Missing page footer on page \(pageIndex + 1)"
            )
        }
    }

    func testExportPDFToUnwritableDestinationPreservesExistingFile() throws {
        let fixture = makeAtlasNotesFixture()
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: ReportVisibilityOptions()
        )
        let pdfData = try service.renderPDF(from: payload)

        // 1. System-protected destination
        let systemBlockedURL = URL(fileURLWithPath: "/System/Library/blocked-report.pdf")
        XCTAssertThrowsError(try service.exportPDF(pdfData, to: systemBlockedURL))

        // 2. Read-only directory containing an existing file
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitloom-readonly-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let targetURL = tempDir.appendingPathComponent("existing.pdf")
        let sentinelBytes = Data("ORIGINAL_SENTINEL_PDF_BYTES".utf8)
        try sentinelBytes.write(to: targetURL)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tempDir.path)

        XCTAssertThrowsError(try service.exportPDF(pdfData, to: targetURL))

        // Restore read/write so we can inspect directory contents cleanly
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
        let survivingBytes = try Data(contentsOf: targetURL)
        XCTAssertEqual(survivingBytes, sentinelBytes)

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(entries, ["existing.pdf"])
    }

    func testExportPDFAtomicWriteSucceedsAndReplacesExistingFileCleanly() throws {
        let fixture = makeAtlasNotesFixture()
        let payload = service.buildPayload(
            from: fixture.snapshot,
            graphNodes: fixture.graphNodes,
            selectedCommitOID: fixture.headOID,
            options: ReportVisibilityOptions()
        )
        let pdfData = try service.renderPDF(from: payload)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitloom-valid-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("report.pdf")
        try Data("OLD_DATA".utf8).write(to: targetURL)
        try service.exportPDF(pdfData, to: targetURL)

        let written = try Data(contentsOf: targetURL)
        XCTAssertEqual(written, pdfData)
        XCTAssertNotNil(PDFDocument(data: written))
    }

    func testShallowBoundaryAndPartialCoverageNoticesRenderExplicitly() throws {
        let period = ReportingPeriod(
            startYear: 2026,
            startMonth: 11,
            startDay: 23,
            endYear: 2026,
            endMonth: 11,
            endDay: 29,
            timeZone: TimeZone(identifier: "UTC") ?? .current,
            preset: .sevenDays
        )
        let oid = "abcd123000000000000000000000000000000001"
        let missingParent = "9999888000000000000000000000000000000002"
        let commit = CommitRecord(
            oid: oid,
            parentOIDs: [missingParent],
            unavailableShallowParentOIDs: [missingParent],
            isShallowBoundary: true,
            subject: "Shallow tip commit",
            authorName: "Alice",
            authorEmail: "alice@example.com",
            authorDate: period.startInstant.addingTimeInterval(3600),
            committerName: "Alice",
            committerEmail: "alice@example.com",
            committerDate: period.startInstant.addingTimeInterval(3600)
        )
        let node = GraphNodeLayout(
            commit: commit,
            rowIndex: 0,
            laneIndex: 0,
            activePassthroughLanes: [],
            paletteRole: .mint,
            glyphShape: .roundedSquare,
            strokeStyle: .solid,
            isHead: true,
            outgoingEdges: [
                GraphEdgeSegment(
                    fromCommitOID: oid,
                    toCommitOID: nil,
                    fromLane: 0,
                    toLane: 0,
                    isMergeSecondaryEdge: false,
                    paletteRole: .mint,
                    strokeStyle: .solid,
                    continuation: .unavailableShallowParent(parentOID: missingParent)
                )
            ],
            accessibilitySummary: "Boundary abcd123"
        )
        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/repos/shallow-repo",
            gitDirPath: "/tmp/repos/shallow-repo/.git",
            commonGitDirPath: "/tmp/repos/shallow-repo/.git",
            displayName: "shallow-repo",
            isLinkedWorktree: false,
            isShallowRepository: true
        )
        let snapshot = RepositorySnapshot(
            sessionID: UUID(),
            generation: 1,
            capturedAt: period.endDayStart,
            repository: repo,
            period: period,
            head: .attached(branchName: "main", oid: oid),
            upstreamStatus: .noConfiguredUpstream,
            localBranchTips: [],
            localBranchTipsInRangeCount: 1,
            tags: [],
            commits: [commit],
            folderActivity: [],
            folderActivityCoverage: .partial(processedCommits: 50, totalCommits: 120),
            workingTree: WorkingTreeSummary(observedAt: period.endDayStart, entries: []),
            unavailableNotices: [UnavailableNotice(code: "shallow", message: "Repository is a shallow clone.")]
        )

        let payload = service.buildPayload(
            from: snapshot,
            graphNodes: [node],
            selectedCommitOID: oid,
            options: ReportVisibilityOptions()
        )
        let pdfData = try service.renderPDF(from: payload)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))
        let text = extractAllText(from: pdfDoc)

        XCTAssertTrue(text.contains("Partial folder activity coverage: 50 of 120"))
        XCTAssertTrue(text.contains("Repository is a shallow clone."))
        XCTAssertTrue(text.contains("Shallow history boundary"))
    }

    // MARK: - Deterministic `atlas-notes` Fixture Builder

    private struct AtlasFixture {
        let snapshot: RepositorySnapshot
        let graphNodes: [GraphNodeLayout]
        let headOID: String
    }

    private func makeAtlasNotesFixture(unavailableNotices: [UnavailableNotice] = []) -> AtlasFixture {
        let tz = TimeZone(identifier: "America/New_York") ?? .current
        let period = ReportingPeriod(
            startYear: 2026,
            startMonth: 11,
            startDay: 23,
            endYear: 2026,
            endMonth: 11,
            endDay: 29,
            timeZone: tz,
            preset: .sevenDays
        )
        let baseDate = period.startInstant.addingTimeInterval(36_000)

        let headOID = "f4d1a62000000000000000000000000000000001"
        let c8OID = "e2b9104000000000000000000000000000000002"
        let c7OID = "c914320000000000000000000000000000000003"
        let c6OID = "b783119000000000000000000000000000000004"
        let c5OID = "a622011000000000000000000000000000000005"
        let c4OID = "9511908000000000000000000000000000000006"
        let c3OID = "8400723000000000000000000000000000000007"
        let c2OID = "7300412000000000000000000000000000000008"
        let c1OID = "6200101000000000000000000000000000000009"

        let mainTip = RefBadge(name: "main", fullRefName: "refs/heads/main", targetOID: headOID, kind: .localBranch, isCurrentHead: true)
        let searchTip = RefBadge(name: "feat/search", fullRefName: "refs/heads/feat/search", targetOID: c7OID, kind: .localBranch)
        let docsTip = RefBadge(name: "docs/onboarding", fullRefName: "refs/heads/docs/onboarding", targetOID: c4OID, kind: .localBranch)
        let releaseTag = RefBadge(name: "atlas-internal-1.4", fullRefName: "refs/tags/atlas-internal-1.4", targetOID: headOID, kind: .tag)

        func makeCommit(
            oid: String,
            parents: [String],
            subject: String,
            author: String = "Elena Vance",
            email: String = "elena@atlas.dev",
            offsetHours: Double,
            badges: [RefBadge] = []
        ) -> CommitRecord {
            let date = baseDate.addingTimeInterval(offsetHours * 3600)
            return CommitRecord(
                oid: oid,
                parentOIDs: parents,
                subject: subject,
                authorName: author,
                authorEmail: email,
                authorDate: date,
                committerName: author,
                committerEmail: email,
                committerDate: date,
                refBadges: badges
            )
        }

        let commits: [CommitRecord] = [
            makeCommit(oid: headOID, parents: [c8OID], subject: "Restore the last open notebook", offsetHours: 140, badges: [mainTip, releaseTag]),
            makeCommit(oid: c8OID, parents: [c7OID, c6OID], subject: "Merge feat/search into main", author: "Marcus Reed", email: "marcus@atlas.dev", offsetHours: 120),
            makeCommit(oid: c7OID, parents: [c5OID], subject: "Index markdown headings incrementally", author: "Marcus Reed", email: "marcus@atlas.dev", offsetHours: 100, badges: [searchTip]),
            makeCommit(oid: c6OID, parents: [c5OID, c4OID], subject: "Merge docs/onboarding into main", offsetHours: 80),
            makeCommit(oid: c5OID, parents: [c3OID], subject: "Add Core notebook persistence store", offsetHours: 60),
            makeCommit(oid: c4OID, parents: [c3OID], subject: "Document keyboard shortcuts", author: "Marcus Reed", email: "marcus@atlas.dev", offsetHours: 48, badges: [docsTip]),
            makeCommit(oid: c3OID, parents: [c2OID], subject: "Wire MainWindow split layout", offsetHours: 36),
            makeCommit(oid: c2OID, parents: [c1OID], subject: "Add unit test harness", offsetHours: 24),
            makeCommit(oid: c1OID, parents: [], subject: "Initial notebook scaffold", offsetHours: 12)
        ]

        let graphNodes: [GraphNodeLayout] = commits.enumerated().map { idx, commit in
            let lane = (idx == 2 || idx == 5) ? 1 : 0
            let role = LanePaletteRole.forLane(lane)
            let style = EdgeStrokeStyle.forLane(lane)
            let shape: NodeGlyphShape = idx == 0 ? .hexagon : (commit.isMerge ? .diamond : .circle)
            let edges = commit.parentOIDs.enumerated().map { edgeIdx, parentOID in
                GraphEdgeSegment(
                    fromCommitOID: commit.oid,
                    toCommitOID: parentOID,
                    fromLane: lane,
                    toLane: edgeIdx > 0 ? 1 : 0,
                    isMergeSecondaryEdge: edgeIdx > 0,
                    paletteRole: role,
                    strokeStyle: style
                )
            }
            let passthroughs: [PassthroughLane] = (idx == 1 || idx == 3 || idx == 4)
                ? [PassthroughLane(laneIndex: 1, paletteRole: .amber, strokeStyle: .dashed)]
                : []
            return GraphNodeLayout(
                commit: commit,
                rowIndex: idx,
                laneIndex: lane,
                activePassthroughLanes: passthroughs,
                paletteRole: role,
                glyphShape: shape,
                strokeStyle: style,
                isHead: idx == 0,
                outgoingEdges: edges,
                accessibilitySummary: "\(shape.legendLabel) \(commit.shortOID), \(commit.subject), by \(commit.authorName)"
            )
        }

        let folderActivity: [FolderActivityStat] = [
            FolderActivityStat(folderName: "Core", additions: 100, deletions: 19, touchedFilesCount: 4),
            FolderActivityStat(folderName: "App", additions: 66, deletions: 14, touchedFilesCount: 3),
            FolderActivityStat(folderName: "Tests", additions: 50, deletions: 11, touchedFilesCount: 3),
            FolderActivityStat(folderName: "Docs", additions: 24, deletions: 4, touchedFilesCount: 2)
        ]

        let headDiff = CommitDiffSummary(
            commitOID: headOID,
            comparison: .parent(oid: c8OID),
            files: [
                ChangedFileStat(path: "Core/NotebookRestore.swift", changeKind: .modified, additions: 21, deletions: 4),
                ChangedFileStat(path: "App/MainWindow.swift", changeKind: .modified, additions: 12, deletions: 3),
                ChangedFileStat(path: "Tests/NotebookRestoreTests.swift", changeKind: .added, additions: 6, deletions: 1)
            ]
        )

        let workingTree = WorkingTreeSummary(
            observedAt: period.endDayStart,
            entries: [
                WorkingTreeEntry(
                    path: "App/MainWindow.swift",
                    isStaged: true,
                    isUnstaged: false,
                    isUntracked: false,
                    isConflicted: false,
                    stagedStatusCode: "M",
                    unstagedStatusCode: ".",
                    additions: 14,
                    deletions: 5
                ),
                WorkingTreeEntry(
                    path: "Docs/DraftNotes.md",
                    isStaged: false,
                    isUnstaged: true,
                    isUntracked: false,
                    isConflicted: false,
                    stagedStatusCode: ".",
                    unstagedStatusCode: "M",
                    additions: 8,
                    deletions: 2
                )
            ]
        )

        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/repos/atlas-notes",
            gitDirPath: "/tmp/repos/atlas-notes/.git",
            commonGitDirPath: "/tmp/repos/atlas-notes/.git",
            displayName: "atlas-notes",
            isLinkedWorktree: false,
            isShallowRepository: false
        )

        let snapshot = RepositorySnapshot(
            sessionID: UUID(),
            generation: 1,
            capturedAt: period.endDayStart,
            repository: repo,
            period: period,
            head: .attached(branchName: "main", oid: headOID),
            upstreamStatus: .inSync(upstreamName: "origin/main"),
            localBranchTips: [mainTip, searchTip, docsTip],
            localBranchTipsInRangeCount: 3,
            tags: [releaseTag],
            commits: commits,
            commitsInRangeCount: 9,
            mergesInRangeCount: 2,
            folderActivity: folderActivity,
            totalFolderAdditions: 240,
            totalFolderDeletions: 48,
            totalFolderChangedLines: 288,
            folderActivityCoverage: .complete,
            workingTree: workingTree,
            commitDiffs: [headOID: headDiff],
            unavailableNotices: unavailableNotices
        )

        return AtlasFixture(snapshot: snapshot, graphNodes: graphNodes, headOID: headOID)
    }

    private func extractAllText(from document: PDFDocument) -> String {
        (0..<document.pageCount)
            .compactMap { document.page(at: $0)?.string }
            .joined(separator: "\n")
    }
}
