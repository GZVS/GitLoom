import XCTest
@testable import GitLoomCore
@testable import GitLoomTestSupport

final class AtlasNotesFixtureTests: XCTestCase {
    func testAtlasNotesInitialAndPostCommitSnapshots() async throws {
        let fixture = try AtlasNotesFixture.create()
        defer { fixture.cleanup() }

        let reader = CLIGitReader()
        let identity = try await reader.resolveRepository(at: fixture.repositoryURL)
        XCTAssertEqual(identity.displayName, "atlas-notes")
        XCTAssertFalse(identity.isLinkedWorktree)
        XCTAssertFalse(identity.isShallowRepository)

        let sessionID = UUID()
        let initial = try await reader.buildSnapshot(
            for: identity,
            sessionID: sessionID,
            generation: 1,
            period: fixture.period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )

        // History counts
        XCTAssertEqual(initial.commitsInRangeCount, 9)
        XCTAssertEqual(initial.commits.count, 9)
        XCTAssertEqual(initial.mergesInRangeCount, 2)
        XCTAssertEqual(initial.localBranchTipsInRangeCount, 3)
        XCTAssertEqual(
            Set(initial.localBranchTips.map(\.name)),
            ["main", "feat/tag-filter", "feat/quick-capture"]
        )

        // HEAD & upstream
        XCTAssertEqual(initial.head, .attached(branchName: "main", oid: fixture.headCommitOID))
        XCTAssertEqual(initial.upstreamStatus, .inSync(upstreamName: "origin/main"))

        // Folder activity totals (excluding M1 & M2)
        let folderTotals = Dictionary(
            uniqueKeysWithValues: initial.folderActivity.map { ($0.folderName, $0.totalChangedLines) }
        )
        XCTAssertEqual(folderTotals, [
            "Core": 119,
            "App": 80,
            "Tests": 61,
            "Docs": 28
        ])
        XCTAssertEqual(initial.totalFolderAdditions, 240)
        XCTAssertEqual(initial.totalFolderDeletions, 48)
        XCTAssertEqual(initial.totalFolderChangedLines, 288)
        XCTAssertEqual(initial.folderActivityCoverage, .complete)

        // HEAD commit diff
        let headCommit = try XCTUnwrap(initial.commits.first { $0.oid == fixture.headCommitOID })
        XCTAssertEqual(headCommit.subject, "Restore the last open notebook")
        let headDiff = try await reader.diffSummary(for: headCommit, in: identity)
        XCTAssertEqual(headDiff.files.count, 3)
        XCTAssertEqual(headDiff.totalAdditions, 39)
        XCTAssertEqual(headDiff.totalDeletions, 8)

        // Working tree
        XCTAssertFalse(initial.workingTree.isClean)
        XCTAssertEqual(initial.workingTree.pendingPathsCount, 2)
        XCTAssertEqual(initial.workingTree.totalAdditions, 22)
        XCTAssertEqual(initial.workingTree.totalDeletions, 7)

        let wtByPath = Dictionary(uniqueKeysWithValues: initial.workingTree.entries.map { ($0.path, $0) })
        XCTAssertEqual(wtByPath["App/MainWindow.swift"]?.additions, 14)
        XCTAssertEqual(wtByPath["App/MainWindow.swift"]?.deletions, 4)
        XCTAssertEqual(wtByPath["Docs/Architecture.md"]?.additions, 8)
        XCTAssertEqual(wtByPath["Docs/Architecture.md"]?.deletions, 3)

        // Commit both pending files on main -> 10 commits, clean tree, 1 ahead
        let postHeadOID = try fixture.commitPendingFilesOnMain()
        let updated = try await reader.buildSnapshot(
            for: identity,
            sessionID: sessionID,
            generation: 2,
            period: fixture.period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )

        XCTAssertEqual(updated.commitsInRangeCount, 10)
        XCTAssertEqual(updated.mergesInRangeCount, 2)
        XCTAssertEqual(updated.head, .attached(branchName: "main", oid: postHeadOID))
        XCTAssertTrue(updated.workingTree.isClean)
        XCTAssertEqual(updated.workingTree.pendingPathsCount, 0)
        XCTAssertEqual(updated.upstreamStatus, .ahead(upstreamName: "origin/main", count: 1))
        XCTAssertEqual(updated.totalFolderAdditions, 262)
        XCTAssertEqual(updated.totalFolderDeletions, 55)
        XCTAssertEqual(updated.totalFolderChangedLines, 317)
    }
}
