import Foundation
import GitLoomCore
import GitLoomTestSupport
import XCTest
@testable import GitLoomUI

@MainActor
final class ReviewWorkflowTests: XCTestCase {
    func testRealRepositoryReviewAndPinnedWorktreeWorkflow() async throws {
        let fixture = try AtlasNotesFixture.create()
        defer { fixture.cleanup() }

        let linkedURL = fixture.rootURL.appendingPathComponent("Review worktree Ω\nNotes ", isDirectory: true)
        try GitFixtureBuilder.runGit(in: fixture.repositoryURL, args: ["worktree", "add", "-b", "review-linked", linkedURL.path])
        try "local review change\n".write(to: linkedURL.appendingPathComponent("review.txt"), atomically: true, encoding: .utf8)
        let combinedPath = "App/MainWindow.swift"
        try GitFixtureBuilder.runGit(in: fixture.repositoryURL, args: ["add", "--", combinedPath])
        let combinedURL = fixture.repositoryURL.appendingPathComponent(combinedPath)
        let stagedContent = try String(contentsOf: combinedURL, encoding: .utf8)
        try (stagedContent + "unstaged detail\n").write(to: combinedURL, atomically: true, encoding: .utf8)

        let suite = "GitLoom.ReviewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = WorkspaceStore(gitReader: CLIGitReader(), monitor: ReviewTestMonitor(), recentPathsDefaults: defaults)
        await workspace.updatePeriod(fixture.period)
        await workspace.openRepository(at: fixture.repositoryURL)
        let review = ReviewStore(workspace: workspace, defaults: defaults)

        review.query = "RESTORE notebook"
        let match = try XCTUnwrap(review.commits.first)
        XCTAssertEqual(review.commits.count, 1)
        XCTAssertEqual(match.oid, fixture.headCommitOID)
        review.selectCommit(match.oid)
        let coreFile = try XCTUnwrap(review.changedFiles.first { $0.path == "Core/NotebookStore.swift" })
        review.selectFile(coreFile.path)
        await review.loadPatch()
        guard case .loaded(let patch) = review.patchState else { return XCTFail("Expected a committed file diff") }
        XCTAssertEqual(patch.status, .available)
        XCTAssertTrue(patch.text.contains("Core/NotebookStore.swift"))

        let app = try XCTUnwrap(workspace.snapshot?.folderActivity.first { $0.folderName == "App" })
        review.showFolderHistory(app)
        await review.loadHistory()
        guard case .loaded(let history) = review.historyState else { return XCTFail("Expected period folder history") }
        XCTAssertTrue(history.contains { $0.oid == fixture.headCommitOID })

        review.mode = .workingTree
        let staged = try XCTUnwrap(review.workingFiles.first { $0.isStaged })
        review.selectFile(staged.path)
        review.stage = .staged
        await review.loadPatch()
        guard case .loaded(let stagedPatch) = review.patchState else { return XCTFail("Expected a staged working-tree diff") }
        XCTAssertEqual(stagedPatch.status, .available)
        XCTAssertFalse(stagedPatch.text.contains("unstaged detail"))
        review.stage = .unstaged
        await review.loadPatch()
        guard case .loaded(let unstagedPatch) = review.patchState else { return XCTFail("Expected an unstaged working-tree diff") }
        XCTAssertTrue(unstagedPatch.text.contains("unstaged detail"))

        let linkedPath = standardPath(linkedURL.path)
        await review.loadWorktrees()
        let row = try XCTUnwrap(review.linkedCheckouts.first { $0.path == linkedPath })
        XCTAssertTrue(row.isLinked)
        XCTAssertEqual(row.branch, "review-linked")
        XCTAssertEqual(row.pendingPaths, 1)
        XCTAssertEqual(row.upstream, .noConfiguredUpstream)

        review.togglePin(row.path)
        workspace.closeRepository()
        let relaunched = ReviewStore(workspace: workspace, defaults: defaults)
        XCTAssertTrue(relaunched.hasPinnedWorktrees)
        XCTAssertTrue(relaunched.isPinned(linkedPath))
        await relaunched.loadWorktrees()
        XCTAssertTrue(relaunched.linkedCheckouts.contains { $0.path == linkedPath && $0.pendingPaths == 1 })
    }
}

private struct ReviewTestMonitor: RepositoryMonitoring {
    func observeChanges(for repository: RepositoryIdentity) -> AsyncStream<RepositoryChangeSignal> {
        AsyncStream { $0.finish() }
    }
}
