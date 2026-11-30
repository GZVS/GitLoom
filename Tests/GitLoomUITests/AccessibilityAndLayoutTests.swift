import AppKit
import SwiftUI
import XCTest
@testable import GitLoomCore
@testable import GitLoomUI

@MainActor
final class AccessibilityAndLayoutTests: XCTestCase {
    func testUIBootstrapSymbolRemainsCompatible() {
        XCTAssertEqual(GitLoomUIBootstrap.moduleName, "GitLoomUI")
    }

    func testLayoutMetricsCompactBreakpoint() {
        XCTAssertTrue(LayoutMetrics.isCompact(width: 720))
        XCTAssertTrue(LayoutMetrics.isCompact(width: 959))
        XCTAssertFalse(LayoutMetrics.isCompact(width: 960))
        XCTAssertFalse(LayoutMetrics.isCompact(width: 1280))
    }

    func testGrayscaleShapeAndStrokeDifferentiation() {
        let styles = (0..<4).map { EdgeStrokeStyle.forLane($0) }
        XCTAssertEqual(styles, [.solid, .dashed, .dashDot, .dotted])
        XCTAssertEqual(Set(styles).count, 4)

        let roles = (0..<3).map { LanePaletteRole.forLane($0) }
        XCTAssertEqual(roles, [.mint, .amber, .lilac])

        let glyphs: [NodeGlyphShape] = [.circle, .diamond, .roundedSquare, .hexagon]
        XCTAssertEqual(Set(glyphs.map(\.legendLabel)).count, 4)
    }

    func testLiteralLocalBranchTipsInRangeLabel_GL09() {
        XCTAssertEqual(LayoutMetrics.localBranchTipsCardTitle, "Local branch tips in range")
    }

    func testKeyboardNavigationSelectsNextPreviousAndHeadCommit() async {
        let suite = "GitLoomUITests.Nav.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/nav-repo",
            gitDirPath: "/tmp/nav-repo/.git",
            commonGitDirPath: "/tmp/nav-repo/.git",
            displayName: "nav-repo",
            isLinkedWorktree: false,
            isShallowRepository: false
        )
        let commits = ["c4", "c3", "c2", "c1"].map { oid in
            CommitRecord(
                oid: oid,
                parentOIDs: [],
                subject: "Commit \(oid)",
                authorName: "Alice",
                authorEmail: "alice@example.com",
                authorDate: Date(timeIntervalSince1970: 1_764_000_000),
                committerName: "Alice",
                committerEmail: "alice@example.com",
                committerDate: Date(timeIntervalSince1970: 1_764_000_000)
            )
        }

        let reader = NavMockReader(repo: repo, headOID: "c3", commits: commits)
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: NavMockMonitor(),
            recentPathsDefaults: defaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.selectedCommitOID, "c3")

        store.selectPreviousCommit()
        XCTAssertEqual(store.selectedCommitOID, "c4")
        store.selectPreviousCommit()
        XCTAssertEqual(store.selectedCommitOID, "c4")

        store.selectNextCommit()
        XCTAssertEqual(store.selectedCommitOID, "c3")
        store.selectNextCommit()
        XCTAssertEqual(store.selectedCommitOID, "c2")
        store.selectNextCommit()
        XCTAssertEqual(store.selectedCommitOID, "c1")
        store.selectNextCommit()
        XCTAssertEqual(store.selectedCommitOID, "c1")

        store.selectHeadCommit()
        XCTAssertEqual(store.selectedCommitOID, "c3")
    }

    func testCoreViewsCanHostInAppKitWindow() async throws {
        let suite = "GitLoomUITests.Host.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let repo = RepositoryIdentity(
            workingTreePath: "/tmp/host-repo",
            gitDirPath: "/tmp/host-repo/.git",
            commonGitDirPath: "/tmp/host-repo/.git",
            displayName: "host-repo",
            isLinkedWorktree: true,
            isShallowRepository: true
        )
        let commit = CommitRecord(
            oid: "abcd1234",
            parentOIDs: [],
            subject: "Host test",
            authorName: "Alice",
            authorEmail: "alice@example.com",
            authorDate: Date(timeIntervalSince1970: 1_764_000_000),
            committerName: "Alice",
            committerEmail: "alice@example.com",
            committerDate: Date(timeIntervalSince1970: 1_764_000_000)
        )
        let reader = NavMockReader(repo: repo, headOID: commit.oid, commits: [commit])
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: NavMockMonitor(),
            reportService: PDFReportService(),
            recentPathsDefaults: defaults,
            recentPathsKey: "recent"
        )
        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))

        let view = MainWorkspaceView(store: store)
        let wideHosting = NSHostingView(rootView: view)
        wideHosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        wideHosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(wideHosting.frame.width, 1100)

        let compactHosting = NSHostingView(rootView: view)
        compactHosting.frame = NSRect(x: 0, y: 0, width: 820, height: 760)
        compactHosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(compactHosting.frame.width, 820)

        let minWidthHosting = NSHostingView(rootView: view)
        minWidthHosting.frame = NSRect(x: 0, y: 0, width: 700, height: 560)
        minWidthHosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(minWidthHosting.frame.width, 700)

        let branchMapHosting = NSHostingView(rootView: BranchMapView(store: store))
        branchMapHosting.frame = NSRect(x: 0, y: 0, width: 700, height: 320)
        branchMapHosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(branchMapHosting.frame.width, 700)

        if let snap = store.snapshot {
            let inspectorHosting = NSHostingView(
                rootView: CommitInspectorView(commit: commit, diff: store.selectedCommitDiff)
            )
            inspectorHosting.frame = NSRect(x: 0, y: 0, width: 500, height: 320)
            inspectorHosting.layoutSubtreeIfNeeded()

            let activityHosting = NSHostingView(rootView: FileActivityView(snapshot: snap))
            activityHosting.frame = NSRect(x: 0, y: 0, width: 500, height: 320)
            activityHosting.layoutSubtreeIfNeeded()
        } else {
            XCTFail("Expected snapshot to be populated")
        }

        store.openExportSheet()
        let draft = try XCTUnwrap(store.activeExportDraft)
        let data = try XCTUnwrap(store.renderExportPDFData(for: draft))
        let sheetHosting = NSHostingView(rootView: ReportExportPresentation(store: store, draft: draft))
        sheetHosting.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        sheetHosting.layoutSubtreeIfNeeded()

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("gitloom-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: destination) }

        let invalidDestination = destination.appendingPathComponent("report.pdf")
        XCTAssertThrowsError(try store.saveExportPDF(data, draftID: draft.id, to: invalidDestination))
        XCTAssertEqual(store.activeExportDraft?.id, draft.id)

        try store.saveExportPDF(data, draftID: draft.id, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertNil(store.activeExportDraft)

        // The outgoing preview can still participate in layout after the save dismisses it.
        sheetHosting.needsLayout = true
        sheetHosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(sheetHosting.frame.width, 900)

        store.openExportSheet()
        let nextDraft = try XCTUnwrap(store.activeExportDraft)
        try store.saveExportPDF(Data("old save completion".utf8), draftID: draft.id, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertEqual(store.activeExportDraft?.id, nextDraft.id)
    }
}

private struct NavMockReader: GitReading {
    let repo: RepositoryIdentity
    let headOID: String
    let commits: [CommitRecord]

    func resolveRepository(at url: URL) async throws -> RepositoryIdentity {
        repo
    }

    func buildSnapshot(
        for repository: RepositoryIdentity,
        sessionID: UUID,
        generation: UInt64,
        period: ReportingPeriod,
        selectedCommitOID: String?,
        maxFullStatCommits: Int?
    ) async throws -> RepositorySnapshot {
        RepositorySnapshot(
            sessionID: sessionID,
            generation: generation,
            capturedAt: Date(timeIntervalSince1970: 1_764_000_000),
            repository: repository,
            period: period,
            head: .attached(branchName: "main", oid: headOID),
            upstreamStatus: .noConfiguredUpstream,
            localBranchTips: [],
            localBranchTipsInRangeCount: 1,
            tags: [],
            commits: commits,
            folderActivity: [],
            workingTree: WorkingTreeSummary(observedAt: Date(timeIntervalSince1970: 1_764_000_000), entries: [])
        )
    }

    func diffSummary(for commit: CommitRecord, in repository: RepositoryIdentity) async throws -> CommitDiffSummary {
        CommitDiffSummary(commitOID: commit.oid, comparison: .rootEmptyTree, files: [])
    }
}

private struct NavMockMonitor: RepositoryMonitoring {
    func observeChanges(for repository: RepositoryIdentity) -> AsyncStream<RepositoryChangeSignal> {
        AsyncStream { _ in }
    }
}
