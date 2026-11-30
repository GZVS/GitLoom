import Foundation
import XCTest
@testable import GitLoomCore
@testable import GitLoomUI

final class WorkspaceStoreTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "GitLoomUITests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    // MARK: - Test Cases

    @MainActor
    func testOpenRepositoryPopulatesSnapshotSelectionAndRecents() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let commits = [
            makeCommit(oid: "aaa1111", parents: ["aaa0000"], subject: "HEAD commit"),
            makeCommit(oid: "aaa0000", parents: [], subject: "Initial commit")
        ]
        let headDiff = CommitDiffSummary(
            commitOID: "aaa1111",
            comparison: .parent(oid: "aaa0000"),
            files: [ChangedFileStat(path: "Sources/App.swift", changeKind: .modified, additions: 12, deletions: 3)]
        )

        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                Self.makeSnapshot(
                    repo: repository,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: "aaa1111",
                    commits: commits,
                    diffs: ["aaa1111": headDiff]
                )
            }
        )
        let monitor = MockRepositoryMonitor()
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: monitor,
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))

        XCTAssertEqual(store.activeRepository, repo)
        XCTAssertEqual(store.snapshot?.commits.count, 2)
        XCTAssertEqual(store.graphPage?.nodes.count, 2)
        XCTAssertEqual(store.selectedCommitOID, "aaa1111")
        XCTAssertEqual(store.selectedCommitDiff, headDiff)
        XCTAssertEqual(store.recentRepositories, [repo.workingTreePath])
        XCTAssertFalse(store.isRefreshing)
        XCTAssertFalse(store.isStaleSnapshot)
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testOpenRepositoryErrorClearsPreviousRepoAndSurfacesTypedError() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repoA = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let commitsA = [makeCommit(oid: "aaa1111", subject: "Alpha")]
        let reader = MockGitReader(
            resolveHandler: { url in
                if url.path == "/tmp/missing" {
                    throw RepositoryOpenError.notAGitRepository(path: url.path)
                }
                return repoA
            },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                Self.makeSnapshot(
                    repo: repository,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: "aaa1111",
                    commits: commitsA
                )
            }
        )
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repoA.workingTreePath))
        XCTAssertNotNil(store.snapshot)

        await store.openRepository(at: URL(fileURLWithPath: "/tmp/missing"))
        XCTAssertNil(store.activeRepository)
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.graphPage)
        XCTAssertEqual(store.lastError, .notAGitRepository(path: "/tmp/missing"))
    }

    @MainActor
    func testSelectionRetainedAcrossRefreshAndFallsBackToHeadWhenAbsent() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let c1 = makeCommit(oid: "1111111", subject: "C1")
        let c2 = makeCommit(oid: "2222222", parents: ["1111111"], subject: "C2")
        let c3 = makeCommit(oid: "3333333", parents: ["2222222"], subject: "C3")
        let c4 = makeCommit(oid: "4444444", parents: ["3333333"], subject: "C4")

        let phase = LockedBox(0)
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                let step = phase.withLock { value -> Int in
                    value += 1
                    return value
                }
                switch step {
                case 1:
                    return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: c3.oid, commits: [c3, c2, c1])
                case 2:
                    return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: c4.oid, commits: [c4, c3, c2, c1])
                default:
                    return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: c4.oid, commits: [c4, c3])
                }
            }
        )

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        store.selectCommit(c2.oid)
        XCTAssertEqual(store.selectedCommitOID, c2.oid)

        // Refresh 2: c4 arrives, c2 remains in commits -> c2 stays selected, c4 marked newly arrived
        await store.refreshNow()
        XCTAssertEqual(store.selectedCommitOID, c2.oid)
        XCTAssertEqual(store.newlyArrivedCommitOIDs, [c4.oid])

        store.clearNewlyArrivedCommits()
        XCTAssertTrue(store.newlyArrivedCommitOIDs.isEmpty)

        // Refresh 3: c2 falls out of commits -> falls back to HEAD (c4)
        await store.refreshNow()
        XCTAssertEqual(store.selectedCommitOID, c4.oid)
    }

    @MainActor
    func testSelectionAndExportRejectDiffsFromPreviousSnapshots() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let original = makeCommit(oid: "1111111", subject: "Original selection")
        let fallback = makeCommit(
            oid: "2222222",
            parents: [original.oid],
            subject: "Fallback selection",
            date: original.committerDate.addingTimeInterval(86_400)
        )
        let originalDiff = CommitDiffSummary(
            commitOID: original.oid,
            comparison: .rootEmptyTree,
            files: [ChangedFileStat(path: "Original.swift", changeKind: .added, additions: 4, deletions: 0)]
        )
        let fallbackDiff = CommitDiffSummary(
            commitOID: fallback.oid,
            comparison: .parent(oid: original.oid),
            files: [ChangedFileStat(path: "Fallback.swift", changeKind: .added, additions: 8, deletions: 0)]
        )

        let lazyDiffStarted = expectation(description: "Fallback diff suspended")
        let lazyDiffFinished = expectation(description: "Superseded fallback diff returned")
        let lazyDiffContinuation = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        let lazyDiffWasCancelled = LockedBox(false)
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                let prefetched = generation < 3 ? originalDiff : fallbackDiff
                return Self.makeSnapshot(
                    repo: repository,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: generation == 1 ? original.oid : fallback.oid,
                    commits: [fallback, original].filter { period.containsCommitterDate($0.committerDate) },
                    diffs: [prefetched.commitOID: prefetched]
                )
            },
            diffHandler: { commit, _ in
                await withCheckedContinuation { continuation in
                    lazyDiffContinuation.withLock { $0 = continuation }
                    lazyDiffStarted.fulfill()
                }
                lazyDiffWasCancelled.withLock { $0 = Task.isCancelled }
                lazyDiffFinished.fulfill()
                return CommitDiffSummary(commitOID: commit.oid, comparison: .rootEmptyTree, files: [])
            }
        )
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            reportService: PDFReportService(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.updateCustomPeriod(startDate: original.committerDate, endDate: original.committerDate)
        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.selectedCommitDiff, originalDiff)

        await store.updateCustomPeriod(startDate: fallback.committerDate, endDate: fallback.committerDate)
        await fulfillment(of: [lazyDiffStarted], timeout: 2.0)
        XCTAssertEqual(store.selectedCommitOID, fallback.oid)
        XCTAssertNil(store.selectedCommitDiff)

        store.openExportSheet()
        let draftWhileLoading = store.activeExportDraft
        XCTAssertEqual(draftWhileLoading?.frozenSelectedCommitOID, fallback.oid)
        XCTAssertNil(draftWhileLoading?.frozenSelectedCommitDiff)
        XCTAssertNil(draftWhileLoading?.frozenSnapshot.commitDiffs[fallback.oid])
        XCTAssertNil(draftWhileLoading.flatMap { store.buildExportPayload(for: $0)?.selectedCommitDiff })

        await store.refreshNow()
        XCTAssertEqual(store.selectedCommitDiff, fallbackDiff)
        lazyDiffContinuation.withLock { $0 }?.resume()
        await fulfillment(of: [lazyDiffFinished], timeout: 2.0)
        XCTAssertTrue(lazyDiffWasCancelled.withLock { $0 })
        XCTAssertEqual(store.selectedCommitDiff, fallbackDiff)
        XCTAssertNil(store.activeExportDraft?.frozenSelectedCommitDiff)

        store.closeExportSheet()
        store.openExportSheet()
        let newPayload = store.activeExportDraft.flatMap { store.buildExportPayload(for: $0) }
        XCTAssertEqual(newPayload?.selectedCommit?.oid, fallback.oid)
        XCTAssertEqual(newPayload?.selectedCommitDiff, fallbackDiff)
    }

    @MainActor
    func testTransientRefreshFailurePreservesStaleSnapshotAndRecovers() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let c1 = makeCommit(oid: "1111111", subject: "C1")

        let shouldFail = LockedBox(false)
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                if shouldFail.withLock({ $0 }) {
                    throw RepositoryOpenError.corruptedRepository(details: "Transient lock")
                }
                return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: c1.oid, commits: [c1])
            }
        )

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertFalse(store.isStaleSnapshot)

        shouldFail.withLock { $0 = true }
        await store.refreshNow()
        XCTAssertNotNil(store.snapshot)
        XCTAssertEqual(store.snapshot?.commits.map(\.oid), [c1.oid])
        XCTAssertTrue(store.isStaleSnapshot)
        XCTAssertNotNil(store.staleRefreshWarning)

        shouldFail.withLock { $0 = false }
        await store.refreshNow()
        XCTAssertFalse(store.isStaleSnapshot)
        XCTAssertNil(store.staleRefreshWarning)
    }

    @MainActor
    func testRapidRepoSwitchRejectsStaleGenerationSnapshot_GL05() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repoA = makeRepo(name: "repoA", path: "/tmp/repo-a")
        let repoB = makeRepo(name: "repoB", path: "/tmp/repo-b")
        let commitA = makeCommit(oid: "aaaa1111", subject: "Repo A commit")
        let commitB = makeCommit(oid: "bbbb2222", subject: "Repo B commit")

        let repoAStarted = expectation(description: "Repo A snapshot started")
        let continuationBox = LockedBox<CheckedContinuation<Void, Never>?>(nil)

        let reader = MockGitReader(
            resolveHandler: { url in
                url.path == repoA.workingTreePath ? repoA : repoB
            },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                if repository.workingTreePath == repoA.workingTreePath {
                    repoAStarted.fulfill()
                    await withCheckedContinuation { continuation in
                        continuationBox.withLock { $0 = continuation }
                    }
                    return Self.makeSnapshot(
                        repo: repoA,
                        sessionID: sessionID,
                        generation: generation,
                        period: period,
                        headOID: commitA.oid,
                        commits: [commitA]
                    )
                }
                return Self.makeSnapshot(
                    repo: repoB,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: commitB.oid,
                    commits: [commitB]
                )
            }
        )

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        let openATask = Task {
            await store.openRepository(at: URL(fileURLWithPath: repoA.workingTreePath))
        }
        await fulfillment(of: [repoAStarted], timeout: 2.0)

        // Rapidly switch to Repo B while Repo A's snapshot build is still in flight
        await store.openRepository(at: URL(fileURLWithPath: repoB.workingTreePath))
        XCTAssertEqual(store.activeRepository, repoB)
        XCTAssertEqual(store.snapshot?.commits.map(\.oid), [commitB.oid])

        // Allow stale Repo A snapshot to complete late
        continuationBox.withLock { $0 }?.resume()
        await openATask.value

        // Repo B must remain authoritative; Repo A must not leak in
        XCTAssertEqual(store.activeRepository, repoB)
        XCTAssertEqual(store.snapshot?.repository, repoB)
        XCTAssertEqual(store.snapshot?.commits.map(\.oid), [commitB.oid])
        XCTAssertEqual(store.selectedCommitOID, commitB.oid)
    }

    @MainActor
    func testFrozenExportDraftImmuneDuringLiveCommitRefresh_GL07() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "atlas-notes", path: "/tmp/atlas-notes")
        let initialCommits = (1...9).reversed().map { idx in
            makeCommit(
                oid: String(format: "commit%02d", idx),
                parents: idx > 1 ? [String(format: "commit%02d", idx - 1)] : [],
                subject: "Commit \(idx)"
            )
        }
        let tenthCommit = makeCommit(oid: "commit10", parents: ["commit09"], subject: "Tenth live commit")

        let returnTenCommits = LockedBox(false)
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                let commits = returnTenCommits.withLock { $0 } ? [tenthCommit] + initialCommits : initialCommits
                return Self.makeSnapshot(
                    repo: repository,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: commits.first!.oid,
                    commits: commits
                )
            }
        )
        let monitor = MockRepositoryMonitor()
        let reportService = MockReportService()

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: monitor,
            reportService: reportService,
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.snapshot?.commitsInRangeCount, 9)

        // Freeze snapshot into export preview
        store.openExportSheet()
        let draftBeforeRefresh = store.activeExportDraft
        XCTAssertNotNil(draftBeforeRefresh)
        XCTAssertEqual(draftBeforeRefresh?.frozenSnapshot.commitsInRangeCount, 9)
        XCTAssertEqual(draftBeforeRefresh?.frozenGraphNodes.count, 9)

        // Commit arrives externally and triggers background refresh via monitor
        returnTenCommits.withLock { $0 = true }
        monitor.emit(.gitMetadataChanged)

        // Wait until live workspace updates to 10 commits
        for _ in 0..<50 {
            if store.snapshot?.commitsInRangeCount == 10 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(store.snapshot?.commitsInRangeCount, 10)
        XCTAssertEqual(store.newlyArrivedCommitOIDs, ["commit10"])

        // Export draft MUST still hold the frozen 9-commit snapshot
        let draftAfterRefresh = store.activeExportDraft
        XCTAssertEqual(draftAfterRefresh?.frozenSnapshot.commitsInRangeCount, 9)
        XCTAssertEqual(draftAfterRefresh?.frozenGraphNodes.count, 9)
        XCTAssertEqual(draftAfterRefresh?.frozenSelectedCommitOID, "commit09")

        let payload = draftAfterRefresh.flatMap { store.buildExportPayload(for: $0) }
        XCTAssertEqual(payload?.commitsInRangeCount, 9)
    }

    @MainActor
    func testLoadMoreAndSearchResultExpandVisiblePage() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "large", path: "/tmp/large")
        let commits = (0..<150).map { idx in
            makeCommit(oid: String(format: "oid%04d", idx), subject: "Commit \(idx)")
        }
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: commits[0].oid, commits: commits)
            }
        )
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.graphPage?.nodes.count, 100)
        XCTAssertEqual(store.graphPage?.hasMorePages, true)

        store.loadMoreCommits()
        XCTAssertEqual(store.visibleCommitLimit, 200)
        XCTAssertEqual(store.graphPage?.nodes.count, 150)
        XCTAssertEqual(store.graphPage?.hasMorePages, false)

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.graphPage?.nodes.count, 100)
        let review = ReviewStore(workspace: store, defaults: testDefaults)
        let match = commits[126]
        review.query = "alice \(match.oid)"
        XCTAssertEqual(review.commits, [match])
        review.selectCommit(match.oid)
        XCTAssertEqual(store.selectedCommitOID, match.oid)
        XCTAssertEqual(store.graphPage?.nodes.count, 150)
        XCTAssertTrue(store.graphPage?.nodes.contains { $0.commit.oid == match.oid } == true)
    }

    @MainActor
    func testSameRepoOutOfOrderGenerationRejected_GL05() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let initial = makeCommit(oid: "init0001", subject: "Initial")
        let staleGen = makeCommit(oid: "stale002", parents: ["init0001"], subject: "Stale Gen 2")
        let newerGen = makeCommit(oid: "newer003", parents: ["init0001"], subject: "Newer Gen 3")

        let gen2Started = expectation(description: "Gen 2 started")
        let gen2Continuation = LockedBox<CheckedContinuation<Void, Never>?>(nil)

        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                if generation == 1 {
                    return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: initial.oid, commits: [initial])
                }
                if generation == 2 {
                    gen2Started.fulfill()
                    await withCheckedContinuation { cont in
                        gen2Continuation.withLock { $0 = cont }
                    }
                    return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: staleGen.oid, commits: [staleGen, initial])
                }
                return Self.makeSnapshot(repo: repository, sessionID: sessionID, generation: generation, period: period, headOID: newerGen.oid, commits: [newerGen, initial])
            }
        )

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertEqual(store.snapshot?.generation, 1)

        // Start slow generation 2
        let gen2Task = Task { await store.refreshNow() }
        await fulfillment(of: [gen2Started], timeout: 2.0)

        // Start and finish faster generation 3
        await store.refreshNow()
        XCTAssertEqual(store.snapshot?.generation, 3)
        XCTAssertEqual(store.snapshot?.commits.first?.oid, newerGen.oid)

        // Let generation 2 finish late; must NOT overwrite generation 3
        gen2Continuation.withLock { $0 }?.resume()
        await gen2Task.value

        XCTAssertEqual(store.snapshot?.generation, 3)
        XCTAssertEqual(store.snapshot?.commits.first?.oid, newerGen.oid)
    }

    @MainActor
    func testRefreshAdvancesRollingPresetsAndPreservesExplicitPeriods() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let timeZone = TimeZone(identifier: "Europe/Athens")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let beforeMidnight = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 23, minute: 59))!
        let afterMidnight = beforeMidnight.addingTimeInterval(120)
        let now = LockedBox(beforeMidnight)
        let repo = makeRepo(name: "alpha", path: "/tmp/repo-alpha")
        let newCommit = makeCommit(oid: "1111111", subject: "After midnight", date: afterMidnight)
        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                Self.makeSnapshot(
                    repo: repository,
                    sessionID: sessionID,
                    generation: generation,
                    period: period,
                    headOID: newCommit.oid,
                    commits: period.containsCommitterDate(newCommit.committerDate) ? [newCommit] : []
                )
            }
        )
        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent",
            nowProvider: { now.withLock { $0 } }
        )

        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        let initialPeriod = store.period
        let afterDefaultMidnight = initialPeriod.endExclusiveInstant.addingTimeInterval(60)
        now.withLock { $0 = afterDefaultMidnight }
        await store.refreshNow()
        let advancedDefault = ReportingPeriod.trailing(days: 7, endingOn: afterDefaultMidnight, timeZone: initialPeriod.timeZone)
        XCTAssertEqual(store.period, advancedDefault)
        XCTAssertEqual(store.snapshot?.period, advancedDefault)

        let historical = ReportingPeriod.trailing(days: 7, endingOn: beforeMidnight, timeZone: timeZone)
        await store.updatePeriod(historical)

        for (preset, days) in [(PeriodPreset.sevenDays, 7), (.fourteenDays, 14), (.thirtyDays, 30)] {
            now.withLock { $0 = beforeMidnight }
            await store.selectPreset(preset)
            XCTAssertEqual(store.snapshot?.period.endDayStart, calendar.startOfDay(for: beforeMidnight))
            XCTAssertEqual(store.snapshot?.commits, [])

            now.withLock { $0 = afterMidnight }
            await store.refreshNow()

            let expected = ReportingPeriod.trailing(days: days, endingOn: afterMidnight, timeZone: timeZone, preset: preset)
            XCTAssertEqual(store.period, expected)
            XCTAssertEqual(store.snapshot?.period, expected)
            XCTAssertEqual(store.snapshot?.commits, [newCommit])
        }

        let custom = ReportingPeriod.custom(from: beforeMidnight, to: beforeMidnight, timeZone: timeZone)
        now.withLock { $0 = beforeMidnight }
        await store.updatePeriod(custom)
        now.withLock { $0 = afterMidnight }
        await store.refreshNow()
        XCTAssertEqual(store.period, custom)
        XCTAssertEqual(store.snapshot?.period, custom)
        XCTAssertEqual(store.snapshot?.commits, [])

        XCTAssertEqual(historical.preset, .sevenDays)
        await store.updatePeriod(historical)
        XCTAssertEqual(store.snapshot?.period, historical)
        now.withLock { $0 = afterMidnight.addingTimeInterval(86_400) }
        await store.refreshNow()
        XCTAssertEqual(store.period, historical)
        XCTAssertEqual(store.snapshot?.period, historical)
        XCTAssertEqual(store.snapshot?.commits, [])
    }

    @MainActor
    func testJumpToLatestActivityUpdatesPeriodAndLoadsCommits() async {
        let (testDefaults, suiteName) = makeIsolatedDefaults()
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let repo = makeRepo(name: "legacy", path: "/tmp/repo-legacy")
        let oldDate = Date(timeIntervalSince1970: 1_735_689_600) // Jan 1, 2025 UTC
        let oldCommit = CommitRecord(
            oid: "old11111",
            parentOIDs: [],
            subject: "Historical commit",
            authorName: "Alice",
            authorEmail: "alice@example.com",
            authorDate: oldDate,
            committerName: "Alice",
            committerEmail: "alice@example.com",
            committerDate: oldDate
        )

        let reader = MockGitReader(
            resolveHandler: { _ in repo },
            snapshotHandler: { repository, sessionID, generation, period, _, _ in
                let inRange = period.containsCommitterDate(oldCommit.committerDate) ? [oldCommit] : []
                return RepositorySnapshot(
                    sessionID: sessionID,
                    generation: generation,
                    capturedAt: Date(),
                    repository: repository,
                    period: period,
                    head: .attached(branchName: "main", oid: oldCommit.oid),
                    upstreamStatus: .noConfiguredUpstream,
                    localBranchTips: [],
                    localBranchTipsInRangeCount: inRange.isEmpty ? 0 : 1,
                    tags: [],
                    commits: inRange,
                    latestCommitDate: oldDate,
                    folderActivity: [],
                    workingTree: WorkingTreeSummary(observedAt: Date(), entries: [])
                )
            }
        )

        let store = WorkspaceStore(
            gitReader: reader,
            monitor: MockRepositoryMonitor(),
            recentPathsDefaults: testDefaults,
            recentPathsKey: "recent"
        )
        await store.openRepository(at: URL(fileURLWithPath: repo.workingTreePath))
        XCTAssertTrue(store.snapshot?.commits.isEmpty == true)
        XCTAssertEqual(store.snapshot?.latestCommitDate, oldDate)

        await store.jumpToLatestActivity()
        XCTAssertEqual(store.period.preset, .custom)
        XCTAssertEqual(store.snapshot?.commits.map(\.oid), [oldCommit.oid])
        let historicalPeriod = store.period

        await store.refreshNow()
        XCTAssertEqual(store.period, historicalPeriod)
        XCTAssertEqual(store.snapshot?.period, historicalPeriod)
        XCTAssertEqual(store.snapshot?.commits.map(\.oid), [oldCommit.oid])
    }

    // MARK: - Helpers

    private func makeRepo(name: String, path: String) -> RepositoryIdentity {
        RepositoryIdentity(
            workingTreePath: path,
            gitDirPath: "\(path)/.git",
            commonGitDirPath: "\(path)/.git",
            displayName: name,
            isLinkedWorktree: false,
            isShallowRepository: false
        )
    }

    private func makeCommit(
        oid: String,
        parents: [String] = [],
        subject: String,
        date: Date = Date(timeIntervalSince1970: 1_764_000_000)
    ) -> CommitRecord {
        CommitRecord(
            oid: oid,
            parentOIDs: parents,
            subject: subject,
            authorName: "Alice",
            authorEmail: "alice@example.com",
            authorDate: date,
            committerName: "Alice",
            committerEmail: "alice@example.com",
            committerDate: date
        )
    }

    private static func makeSnapshot(
        repo: RepositoryIdentity,
        sessionID: UUID,
        generation: UInt64,
        period: ReportingPeriod,
        headOID: String,
        commits: [CommitRecord],
        diffs: [String: CommitDiffSummary] = [:]
    ) -> RepositorySnapshot {
        RepositorySnapshot(
            sessionID: sessionID,
            generation: generation,
            capturedAt: Date(timeIntervalSince1970: 1_764_001_000),
            repository: repo,
            period: period,
            head: .attached(branchName: "main", oid: headOID),
            upstreamStatus: .inSync(upstreamName: "origin/main"),
            localBranchTips: [],
            localBranchTipsInRangeCount: 1,
            tags: [],
            commits: commits,
            folderActivity: [],
            workingTree: WorkingTreeSummary(observedAt: Date(timeIntervalSince1970: 1_764_001_000), entries: []),
            commitDiffs: diffs
        )
    }
}

// MARK: - Concurrency & Mock Helpers

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class MockGitReader: GitReading, @unchecked Sendable {
    let resolveHandler: @Sendable (URL) async throws -> RepositoryIdentity
    let snapshotHandler: @Sendable (RepositoryIdentity, UUID, UInt64, ReportingPeriod, String?, Int?) async throws -> RepositorySnapshot
    let diffHandler: @Sendable (CommitRecord, RepositoryIdentity) async throws -> CommitDiffSummary

    init(
        resolveHandler: @escaping @Sendable (URL) async throws -> RepositoryIdentity,
        snapshotHandler: @escaping @Sendable (RepositoryIdentity, UUID, UInt64, ReportingPeriod, String?, Int?) async throws -> RepositorySnapshot,
        diffHandler: @escaping @Sendable (CommitRecord, RepositoryIdentity) async throws -> CommitDiffSummary = { commit, _ in
            CommitDiffSummary(
                commitOID: commit.oid,
                comparison: commit.parentOIDs.first.map { .parent(oid: $0) } ?? .rootEmptyTree,
                files: []
            )
        }
    ) {
        self.resolveHandler = resolveHandler
        self.snapshotHandler = snapshotHandler
        self.diffHandler = diffHandler
    }

    func resolveRepository(at url: URL) async throws -> RepositoryIdentity {
        try await resolveHandler(url)
    }

    func buildSnapshot(
        for repository: RepositoryIdentity,
        sessionID: UUID,
        generation: UInt64,
        period: ReportingPeriod,
        selectedCommitOID: String?,
        maxFullStatCommits: Int?
    ) async throws -> RepositorySnapshot {
        try await snapshotHandler(repository, sessionID, generation, period, selectedCommitOID, maxFullStatCommits)
    }

    func diffSummary(for commit: CommitRecord, in repository: RepositoryIdentity) async throws -> CommitDiffSummary {
        try await diffHandler(commit, repository)
    }
}

private final class MockRepositoryMonitor: RepositoryMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncStream<RepositoryChangeSignal>.Continuation] = []

    func observeChanges(for repository: RepositoryIdentity) -> AsyncStream<RepositoryChangeSignal> {
        AsyncStream { continuation in
            lock.lock()
            continuations.append(continuation)
            lock.unlock()
        }
    }

    func emit(_ signal: RepositoryChangeSignal) {
        lock.lock()
        let active = continuations
        lock.unlock()
        for continuation in active {
            continuation.yield(signal)
        }
    }
}

private struct MockReportService: ReportPDFProviding {
    func buildPayload(
        from snapshot: RepositorySnapshot,
        graphNodes: [GraphNodeLayout],
        selectedCommitOID: String?,
        options: ReportVisibilityOptions
    ) -> ImmutableReportPayload {
        ImmutableReportPayload(
            repositoryDisplayName: options.effectiveOmitRepositoryName ? "Repository" : snapshot.repository.displayName,
            repositoryPath: options.effectiveOmitRepositoryPath ? nil : snapshot.repository.workingTreePath,
            periodLabel: snapshot.period.formattedRangeLabel,
            timeZoneIdentifier: snapshot.period.timeZoneIdentifier,
            capturedAt: snapshot.capturedAt,
            headSummary: snapshot.head.summaryLabel,
            commitsInRangeCount: snapshot.commitsInRangeCount,
            localBranchTipsInRangeCount: snapshot.localBranchTipsInRangeCount,
            mergesInRangeCount: snapshot.mergesInRangeCount,
            pendingPathsCount: snapshot.workingTree.pendingPathsCount,
            upstreamSummary: snapshot.upstreamStatus.displayTitle,
            graphNodes: graphNodes,
            totalGraphCommits: snapshot.commits.count,
            folderActivity: snapshot.folderActivity,
            totalAdditions: snapshot.totalFolderAdditions,
            totalDeletions: snapshot.totalFolderDeletions,
            totalChangedLines: snapshot.totalFolderChangedLines,
            selectedCommit: snapshot.commits.first(where: { $0.oid == selectedCommitOID }),
            selectedCommitDiff: selectedCommitOID.flatMap { snapshot.commitDiffs[$0] },
            workingTree: snapshot.workingTree,
            options: options
        )
    }

    func renderPDF(from payload: ImmutableReportPayload) throws -> Data {
        Data("PDF(\(payload.commitsInRangeCount))".utf8)
    }

    func exportPDF(_ data: Data, to destinationURL: URL) throws {
        try data.write(to: destinationURL, options: .atomic)
    }
}
