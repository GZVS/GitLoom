import CryptoKit
import Foundation
import XCTest
@testable import GitLoomCore
@testable import GitLoomTestSupport

final class GitAcceptanceTests: XCTestCase {

    // MARK: - GL-01: Open ordinary checkout, empty repo with untracked file, non-git, missing, permission denied, missing git

    func testGL01RepositoryOpenAndErrorStates() async throws {
        let reader = CLIGitReader()
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-gl01-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Missing folder
        let missingURL = tempRoot.appendingPathComponent("does-not-exist")
        do {
            _ = try await reader.resolveRepository(at: missingURL)
            XCTFail("Expected folderNotFound")
        } catch let error as RepositoryOpenError {
            guard case .folderNotFound = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        // 2. Non-git folder
        let nonGitURL = tempRoot.appendingPathComponent("plain-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: nonGitURL, withIntermediateDirectories: true)
        do {
            _ = try await reader.resolveRepository(at: nonGitURL)
            XCTFail("Expected notAGitRepository")
        } catch let error as RepositoryOpenError {
            guard case .notAGitRepository = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        // 3. Permission denied folder
        let lockedURL = tempRoot.appendingPathComponent("locked-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedURL.path)
        }
        do {
            _ = try await reader.resolveRepository(at: lockedURL)
            XCTFail("Expected permissionDenied")
        } catch let error as RepositoryOpenError {
            guard case .permissionDenied = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        // 4. Missing git executable
        let badGitReader = CLIGitReader(gitExecutablePath: "/nonexistent/git-binary")
        let emptyRepoURL = tempRoot.appendingPathComponent("empty-repo", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: emptyRepoURL, initialBranch: "main")
        do {
            _ = try await badGitReader.resolveRepository(at: emptyRepoURL)
            XCTFail("Expected gitExecutableUnavailable")
        } catch let error as RepositoryOpenError {
            guard case .gitExecutableUnavailable = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        // 5. Empty repo with untracked file (and staged file)
        try GitFixtureBuilder.writeNewFile(in: emptyRepoURL, relativePath: "README.md", lineCount: 3, seed: "empty")
        let identity = try await reader.resolveRepository(at: emptyRepoURL)
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 23,
            endYear: 2026, endMonth: 11, endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let snapshot = try await reader.buildSnapshot(
            for: identity,
            sessionID: UUID(),
            generation: 1,
            period: period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )
        XCTAssertEqual(snapshot.head, .unborn(branchName: "main"))
        XCTAssertEqual(snapshot.upstreamStatus, .unbornHead)
        XCTAssertTrue(snapshot.commits.isEmpty)
        XCTAssertEqual(snapshot.workingTree.pendingPathsCount, 1)
        XCTAssertEqual(snapshot.workingTree.untrackedCount, 1)
        XCTAssertEqual(snapshot.workingTree.entries.first?.path, "README.md")
    }

    // MARK: - GL-02: Shared ancestors counted once, merge, annotated tag dereference, deleted branch, out-of-range parent

    func testGL02BranchReachabilityTagsAndDeletedBranch() async throws {
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-gl02-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let repoURL = tempRoot.appendingPathComponent("repo", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: repoURL, initialBranch: "main")

        // Out-of-range parent commit on Nov 20, 2026
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/Base.swift", lineCount: 10, seed: "base")
        let oldParentOID = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Old base commit outside period",
            isoDate: "2026-11-20T12:00:00Z"
        )

        // Shared ancestor in range (Nov 24)
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/Shared.swift", lineCount: 12, seed: "shared")
        let sharedOID = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Shared ancestor commit",
            isoDate: "2026-11-24T10:00:00Z"
        )

        // Feature branch 1 (surviving)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-b", "feat/one"])
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/One.swift", lineCount: 5, seed: "one")
        let featOneOID = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Feature one commit",
            isoDate: "2026-11-25T10:00:00Z"
        )

        // Feature branch 2 (will be merged and deleted)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "main"])
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-b", "feat/deleted-branch"])
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/Two.swift", lineCount: 7, seed: "two")
        let featTwoOID = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Feature two commit",
            isoDate: "2026-11-26T10:00:00Z"
        )

        // Merge feat/deleted-branch into main and delete the branch ref
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "main"])
        let mergeOID = try GitFixtureBuilder.mergeNoFF(
            in: repoURL,
            branch: "feat/deleted-branch",
            message: "Merge temporary branch",
            isoDate: "2026-11-27T10:00:00Z"
        )
        try GitFixtureBuilder.runGit(in: repoURL, args: ["branch", "-d", "feat/deleted-branch"])

        // Annotated tag on sharedOID (tag object SHA != sharedOID!)
        try GitFixtureBuilder.runGit(
            in: repoURL,
            args: ["tag", "-a", "v0.9.0", sharedOID, "-m", "Annotated release tag"],
            environmentOverrides: [
                "GIT_COMMITTER_NAME": "Tag Bot",
                "GIT_COMMITTER_EMAIL": "tag@gitloom.local",
                "GIT_COMMITTER_DATE": "2026-11-27T11:00:00Z"
            ]
        )

        let reader = CLIGitReader()
        let identity = try await reader.resolveRepository(at: repoURL)
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 23,
            endYear: 2026, endMonth: 11, endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let snapshot = try await reader.buildSnapshot(
            for: identity,
            sessionID: UUID(),
            generation: 1,
            period: period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )

        // Unique commits in range: sharedOID, featOneOID, featTwoOID, mergeOID = 4 (oldParentOID excluded)
        XCTAssertEqual(snapshot.commitsInRangeCount, 4)
        XCTAssertEqual(Set(snapshot.commits.map(\.oid)), [sharedOID, featOneOID, featTwoOID, mergeOID])
        XCTAssertFalse(snapshot.commits.contains { $0.oid == oldParentOID })
        XCTAssertEqual(snapshot.mergesInRangeCount, 1)

        // Out-of-range parent is preserved on sharedOID
        let sharedCommit = try XCTUnwrap(snapshot.commits.first { $0.oid == sharedOID })
        XCTAssertEqual(sharedCommit.parentOIDs, [oldParentOID])

        // Deleted branch name must not appear
        XCTAssertEqual(Set(snapshot.localBranchTips.map(\.name)), ["main", "feat/one"])
        XCTAssertFalse(snapshot.commits.flatMap(\.refBadges).contains { $0.name.contains("deleted-branch") })

        // Annotated tag must dereference to sharedOID
        let tagBadge = try XCTUnwrap(snapshot.tags.first { $0.name == "v0.9.0" })
        XCTAssertEqual(tagBadge.targetOID, sharedOID)
        XCTAssertTrue(sharedCommit.refBadges.contains(tagBadge))
    }

    // MARK: - GL-03: MM staged+unstaged, rename, conflict, binary, spaces & Unicode, Root files bucket

    func testGL03WorkingTreeEdgeCasesAndUnicodeAndBinary() async throws {
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-gl03-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let repoURL = tempRoot.appendingPathComponent("repo", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: repoURL, initialBranch: "main")

        // Commit 1: root file + normal file + file to rename + conflict target + binary asset
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "README.md", lineCount: 4, seed: "root")
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Docs/Old Name.md", lineCount: 6, seed: "rename-src")
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/Notes.txt", lineCount: 5, seed: "mm-base")
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/Conflict.txt", lineCount: 2, seed: "conflict-base")

        let binaryURL = repoURL.appendingPathComponent("Assets/icon.bin")
        try FileManager.default.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x00, 0xFF, 0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: binaryURL)

        let c1 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Initial files including binary and root file",
            isoDate: "2026-11-25T10:00:00Z"
        )

        // Create conflict branch
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-b", "side"])
        try "side branch content\nline2\n".write(
            to: repoURL.appendingPathComponent("Core/Conflict.txt"),
            atomically: true,
            encoding: .utf8
        )
        try GitFixtureBuilder.commitAll(in: repoURL, message: "Side edit", isoDate: "2026-11-26T10:00:00Z")

        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "main"])
        try "main branch content\nline2\n".write(
            to: repoURL.appendingPathComponent("Core/Conflict.txt"),
            atomically: true,
            encoding: .utf8
        )
        try GitFixtureBuilder.commitAll(in: repoURL, message: "Main edit", isoDate: "2026-11-26T11:00:00Z")

        // Trigger conflict (git merge returns exit code 1)
        _ = try? GitFixtureBuilder.runGit(in: repoURL, args: ["merge", "side"])

        // Staged + unstaged MM edit
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Core/Notes.txt",
            additions: 2,
            deletions: 1,
            tag: "mm-staged"
        )
        try GitFixtureBuilder.runGit(in: repoURL, args: ["add", "Core/Notes.txt"])
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Core/Notes.txt",
            additions: 1,
            deletions: 0,
            tag: "mm-unstaged"
        )

        // Rename with spaces & Unicode
        try GitFixtureBuilder.runGit(
            in: repoURL,
            args: ["mv", "Docs/Old Name.md", "Docs/Café Notes 🚀.md"]
        )

        // Untracked file with spaces & Unicode
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Root Draft — naïve.txt",
            lineCount: 2,
            seed: "unicode"
        )

        let reader = CLIGitReader()
        let identity = try await reader.resolveRepository(at: repoURL)
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 23,
            endYear: 2026, endMonth: 11, endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let snapshot = try await reader.buildSnapshot(
            for: identity,
            sessionID: UUID(),
            generation: 1,
            period: period,
            selectedCommitOID: c1,
            maxFullStatCommits: nil
        )

        // Check Root files bucket & Binary exclusion in folder activity
        let foldersByName = Dictionary(uniqueKeysWithValues: snapshot.folderActivity.map { ($0.folderName, $0) })
        XCTAssertEqual(foldersByName["Root files"]?.additions, 4)
        XCTAssertEqual(foldersByName["Assets"]?.binaryFilesCount, 1)
        XCTAssertEqual(foldersByName["Assets"]?.additions, 0)
        XCTAssertEqual(foldersByName["Assets"]?.deletions, 0)

        let c1Diff = try XCTUnwrap(snapshot.commitDiffs[c1])
        let binStat = try XCTUnwrap(c1Diff.files.first { $0.path == "Assets/icon.bin" })
        XCTAssertTrue(binStat.isBinary)
        XCTAssertNil(binStat.additions)
        XCTAssertNil(binStat.deletions)
        XCTAssertEqual(c1Diff.binaryFilesCount, 1)

        // Working tree checks: 4 distinct pending paths
        XCTAssertEqual(snapshot.workingTree.pendingPathsCount, 4)
        XCTAssertEqual(snapshot.workingTree.conflictedCount, 1)
        XCTAssertEqual(snapshot.workingTree.untrackedCount, 1)

        let entriesByPath = Dictionary(uniqueKeysWithValues: snapshot.workingTree.entries.map { ($0.path, $0) })

        let mmEntry = try XCTUnwrap(entriesByPath["Core/Notes.txt"])
        XCTAssertTrue(mmEntry.isStaged)
        XCTAssertTrue(mmEntry.isUnstaged)
        XCTAssertEqual(mmEntry.stagedStatusCode, "M")
        XCTAssertEqual(mmEntry.unstagedStatusCode, "M")

        let renamedEntry = try XCTUnwrap(entriesByPath["Docs/Café Notes 🚀.md"])
        XCTAssertEqual(renamedEntry.originalPath, "Docs/Old Name.md")
        XCTAssertTrue(renamedEntry.isStaged)

        let conflictEntry = try XCTUnwrap(entriesByPath["Core/Conflict.txt"])
        XCTAssertTrue(conflictEntry.isConflicted)

        let untrackedEntry = try XCTUnwrap(entriesByPath["Root Draft — naïve.txt"])
        XCTAssertTrue(untrackedEntry.isUntracked)
    }

    // MARK: - GL-04: Upstream states, detached HEAD, linked worktree

    func testGL04UpstreamStatesDetachedHeadAndLinkedWorktree() async throws {
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-gl04-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let remoteURL = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let localURL = tempRoot.appendingPathComponent("local", isDirectory: true)
        let peerURL = tempRoot.appendingPathComponent("peer", isDirectory: true)
        let worktreeURL = tempRoot.appendingPathComponent("linked-wt", isDirectory: true)

        try FileManager.default.createDirectory(at: remoteURL, withIntermediateDirectories: true)
        try GitFixtureBuilder.runGit(in: remoteURL, args: ["init", "--bare", "-b", "main"])
        try GitFixtureBuilder.initRepository(at: localURL, initialBranch: "main")

        try GitFixtureBuilder.writeNewFile(in: localURL, relativePath: "Core/App.swift", lineCount: 5, seed: "1")
        let c1 = try GitFixtureBuilder.commitAll(in: localURL, message: "Init", isoDate: "2026-11-24T10:00:00Z")

        let reader = CLIGitReader()
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 23,
            endYear: 2026, endMonth: 11, endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        // 1. noConfiguredUpstream
        let identity = try await reader.resolveRepository(at: localURL)
        var snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 1, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .noConfiguredUpstream)

        // 2. missingUpstreamRef (configured remote+merge before fetch/push)
        try GitFixtureBuilder.runGit(in: localURL, args: ["remote", "add", "origin", remoteURL.path])
        try GitFixtureBuilder.runGit(in: localURL, args: ["config", "branch.main.remote", "origin"])
        try GitFixtureBuilder.runGit(in: localURL, args: ["config", "branch.main.merge", "refs/heads/main"])
        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 2, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .missingUpstreamRef(upstreamName: "origin/main"))

        // 3. inSync
        try GitFixtureBuilder.runGit(in: localURL, args: ["push", "-u", "origin", "main"])
        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 3, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .inSync(upstreamName: "origin/main"))

        // 4. ahead
        try GitFixtureBuilder.writeNewFile(in: localURL, relativePath: "Core/Ahead.swift", lineCount: 3, seed: "ahead")
        _ = try GitFixtureBuilder.commitAll(in: localURL, message: "Ahead 1", isoDate: "2026-11-25T10:00:00Z")
        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 4, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .ahead(upstreamName: "origin/main", count: 1))

        // 5. diverged (peer pushes 2 commits to origin, local fetches origin without merging)
        try GitFixtureBuilder.runGit(args: ["clone", remoteURL.path, peerURL.path])
        try GitFixtureBuilder.runGit(in: peerURL, args: ["config", "user.name", "Peer"])
        try GitFixtureBuilder.runGit(in: peerURL, args: ["config", "user.email", "peer@gitloom.local"])
        try GitFixtureBuilder.writeNewFile(in: peerURL, relativePath: "Core/Peer1.swift", lineCount: 2, seed: "p1")
        _ = try GitFixtureBuilder.commitAll(in: peerURL, message: "Peer 1", isoDate: "2026-11-25T11:00:00Z")
        try GitFixtureBuilder.writeNewFile(in: peerURL, relativePath: "Core/Peer2.swift", lineCount: 2, seed: "p2")
        _ = try GitFixtureBuilder.commitAll(in: peerURL, message: "Peer 2", isoDate: "2026-11-25T12:00:00Z")
        try GitFixtureBuilder.runGit(in: peerURL, args: ["push", "origin", "main"])
        try GitFixtureBuilder.runGit(in: localURL, args: ["fetch", "origin"])

        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 5, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .diverged(upstreamName: "origin/main", ahead: 1, behind: 2))

        // 6. behind (reset local main to origin/main~1)
        try GitFixtureBuilder.runGit(in: localURL, args: ["reset", "--hard", "origin/main~1"])
        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 6, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.upstreamStatus, .behind(upstreamName: "origin/main", count: 1))

        // 7. detachedHead
        try GitFixtureBuilder.runGit(in: localURL, args: ["checkout", c1])
        snap = try await reader.buildSnapshot(for: identity, sessionID: UUID(), generation: 7, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        XCTAssertEqual(snap.head, .detached(oid: c1))
        XCTAssertEqual(snap.upstreamStatus, .detachedHead)

        // 8. linked worktree on its own branch
        try GitFixtureBuilder.runGit(in: localURL, args: ["checkout", "main"])
        try GitFixtureBuilder.runGit(in: localURL, args: ["worktree", "add", "-b", "wt-branch", worktreeURL.path])
        let wtIdentity = try await reader.resolveRepository(at: worktreeURL)
        XCTAssertTrue(wtIdentity.isLinkedWorktree)
        XCTAssertNotEqual(wtIdentity.gitDirPath, wtIdentity.commonGitDirPath)
        XCTAssertEqual(wtIdentity.commonGitDirPath, identity.commonGitDirPath)

        try GitFixtureBuilder.writeNewFile(in: worktreeURL, relativePath: "WorktreeOnly.txt", lineCount: 3, seed: "wt")
        let wtSnap = try await reader.buildSnapshot(for: wtIdentity, sessionID: UUID(), generation: 8, period: period, selectedCommitOID: nil, maxFullStatCommits: nil)
        if case .attached(let branchName, _) = wtSnap.head {
            XCTAssertEqual(branchName, "wt-branch")
        } else {
            XCTFail("Expected attached wt-branch head, got \(wtSnap.head)")
        }
        XCTAssertEqual(wtSnap.workingTree.pendingPathsCount, 1)
        XCTAssertEqual(wtSnap.workingTree.entries.first?.path, "WorktreeOnly.txt")
    }

    // MARK: - GL-05: Read-only SHA256 + mtime invariant & debounced RepositoryMonitor burst coalescing

    func testGL05ReadOnlyInvariantAndDebouncedMonitor() async throws {
        let fixture = try AtlasNotesFixture.create()
        defer { fixture.cleanup() }

        let beforeDigest = try directoryFingerprint(at: fixture.repositoryURL)

        let reader = CLIGitReader()
        let identity = try await reader.resolveRepository(at: fixture.repositoryURL)
        let snapshot = try await reader.buildSnapshot(
            for: identity,
            sessionID: UUID(),
            generation: 1,
            period: fixture.period,
            selectedCommitOID: fixture.headCommitOID,
            maxFullStatCommits: nil
        )
        _ = try await reader.diffSummary(for: snapshot.commits.first!, in: identity)

        let afterDigest = try directoryFingerprint(at: fixture.repositoryURL)
        XCTAssertEqual(beforeDigest, afterDigest, "GitLoom inspection must never mutate .git or working tree files")

        // Monitor burst test
        let monitor = RepositoryMonitor(debounceInterval: .milliseconds(150))
        let stream = monitor.observeChanges(for: identity)

        final class SignalCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var signals: [RepositoryChangeSignal] = []
            func append(_ s: RepositoryChangeSignal) {
                lock.lock()
                signals.append(s)
                lock.unlock()
            }
            func all() -> [RepositoryChangeSignal] {
                lock.lock()
                defer { lock.unlock() }
                return signals
            }
        }

        let collector = SignalCollector()
        let consumeTask = Task {
            for await signal in stream {
                collector.append(signal)
            }
        }

        // Allow FSEvents stream registration on background queue
        try await Task.sleep(for: .milliseconds(150))

        // Rapid burst of 12 working-tree writes
        for index in 0..<12 {
            try GitFixtureBuilder.writeNewFile(
                in: fixture.repositoryURL,
                relativePath: "Docs/burst-\(index).md",
                lineCount: 2,
                seed: "burst-\(index)"
            )
        }

        // Wait past debounce window
        try await Task.sleep(for: .milliseconds(500))
        let burstSignals = collector.all()
        XCTAssertGreaterThanOrEqual(burstSignals.count, 1)
        XCTAssertLessThanOrEqual(burstSignals.count, 2, "12 rapid writes must coalesce via debounce, got \(burstSignals)")

        // External commit should emit gitMetadataChanged
        _ = try GitFixtureBuilder.commitAll(
            in: fixture.repositoryURL,
            message: "External burst commit",
            isoDate: "2026-11-29T19:00:00Z"
        )
        try await Task.sleep(for: .milliseconds(500))
        let allSignals = collector.all()
        XCTAssertTrue(allSignals.contains(.gitMetadataChanged), "Expected .gitMetadataChanged in \(allSignals)")

        consumeTask.cancel()
        _ = await consumeTask.result
    }

    // MARK: - GL-06: Midnight & DST boundaries, true root, shallow clone, merge exclusion, partial coverage

    func testGL06TimeZoneDSTTrueRootShallowAndPartialCoverage() async throws {
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-gl06-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let repoURL = tempRoot.appendingPathComponent("tz-repo", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: repoURL, initialBranch: "main")

        // America/New_York fall-back DST day: November 1, 2026
        // 2026-10-31T23:59:59-04:00 -> before Nov 1 (excluded)
        // 2026-11-01T00:00:00-04:00 -> midnight start of Nov 1 (included)
        // 2026-11-01T01:30:00-04:00 -> EDT pre-fallback (included)
        // 2026-11-01T01:30:00-05:00 -> EST post-fallback (included)
        // 2026-11-01T23:59:59-05:00 -> last second of Nov 1 (included)
        // 2026-11-02T00:00:00-05:00 -> midnight start of Nov 2 (excluded)
        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "RootFile.txt", lineCount: 5, seed: "r1")
        let rootOID = try GitFixtureBuilder.commitAll(in: repoURL, message: "True root", isoDate: "2026-10-31T23:59:59-04:00")

        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/A.swift", lineCount: 4, seed: "a")
        let dstStart = try GitFixtureBuilder.commitAll(in: repoURL, message: "Midnight Nov 1 EDT", isoDate: "2026-11-01T00:00:00-04:00")

        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/B.swift", lineCount: 6, seed: "b")
        let dstPre = try GitFixtureBuilder.commitAll(in: repoURL, message: "01:30 EDT", isoDate: "2026-11-01T01:30:00-04:00")

        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/C.swift", lineCount: 8, seed: "c")
        let dstPost = try GitFixtureBuilder.commitAll(in: repoURL, message: "01:30 EST", isoDate: "2026-11-01T01:30:00-05:00")

        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/D.swift", lineCount: 10, seed: "d")
        let dstEnd = try GitFixtureBuilder.commitAll(in: repoURL, message: "23:59:59 EST", isoDate: "2026-11-01T23:59:59-05:00")

        try GitFixtureBuilder.writeNewFile(in: repoURL, relativePath: "Core/E.swift", lineCount: 12, seed: "e")
        let afterMidnight = try GitFixtureBuilder.commitAll(in: repoURL, message: "Midnight Nov 2 EST", isoDate: "2026-11-02T00:00:00-05:00")

        let reader = CLIGitReader()
        let nyTimeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let nov1Period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 1,
            endYear: 2026, endMonth: 11, endDay: 1,
            timeZone: nyTimeZone
        )

        let fullIdentity = try await reader.resolveRepository(at: repoURL)
        let nySnap = try await reader.buildSnapshot(
            for: fullIdentity,
            sessionID: UUID(),
            generation: 1,
            period: nov1Period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )

        XCTAssertEqual(Set(nySnap.commits.map(\.oid)), [dstStart, dstPre, dstPost, dstEnd])
        XCTAssertFalse(nySnap.commits.contains { $0.oid == rootOID || $0.oid == afterMidnight })
        XCTAssertEqual(nySnap.totalFolderAdditions, 4 + 6 + 8 + 10)

        // True root check across full multi-day period
        let widePeriod = ReportingPeriod(
            startYear: 2026, startMonth: 10, startDay: 30,
            endYear: 2026, endMonth: 11, endDay: 3,
            timeZone: nyTimeZone
        )
        let wideSnap = try await reader.buildSnapshot(
            for: fullIdentity,
            sessionID: UUID(),
            generation: 2,
            period: widePeriod,
            selectedCommitOID: rootOID,
            maxFullStatCommits: 2
        )
        let rootCommit = try XCTUnwrap(wideSnap.commits.first { $0.oid == rootOID })
        XCTAssertTrue(rootCommit.isTrueRoot)
        XCTAssertFalse(rootCommit.isShallowBoundary)
        let rootDiff = try await reader.diffSummary(for: rootCommit, in: fullIdentity)
        XCTAssertEqual(rootDiff.comparison, .rootEmptyTree)
        XCTAssertEqual(rootDiff.totalAdditions, 5)

        // Partial coverage check when maxFullStatCommits == 2 out of 6 non-merge commits
        XCTAssertEqual(wideSnap.folderActivityCoverage, .partial(processedCommits: 2, totalCommits: 6))
        XCTAssertTrue(wideSnap.unavailableNotices.contains { $0.code == "partial-folder-activity" })

        // Shallow clone (--depth 2) check
        let shallowURL = tempRoot.appendingPathComponent("shallow-clone", isDirectory: true)
        try GitFixtureBuilder.runGit(args: ["clone", "--depth", "2", "file://\(repoURL.path)", shallowURL.path])

        let shallowIdentity = try await reader.resolveRepository(at: shallowURL)
        XCTAssertTrue(shallowIdentity.isShallowRepository)

        let shallowSnap = try await reader.buildSnapshot(
            for: shallowIdentity,
            sessionID: UUID(),
            generation: 3,
            period: widePeriod,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )
        XCTAssertEqual(shallowSnap.commitsInRangeCount, 2)
        XCTAssertTrue(shallowSnap.unavailableNotices.contains { $0.code == "shallow-history" })

        let boundaryCommit = try XCTUnwrap(shallowSnap.commits.first { $0.oid == dstEnd })
        XCTAssertTrue(boundaryCommit.isShallowBoundary)
        XCTAssertFalse(boundaryCommit.isTrueRoot)
        XCTAssertEqual(boundaryCommit.unavailableShallowParentOIDs, [dstPost])

        let boundaryDiff = try await reader.diffSummary(for: boundaryCommit, in: shallowIdentity)
        XCTAssertEqual(boundaryDiff.comparison, .unavailableShallowParent(oid: dstPost))
        XCTAssertTrue(boundaryDiff.files.isEmpty)
    }

    // MARK: - Scale fixture, large pipe (>64KB), partial clone error, and RecentRepositoriesStore

    func testScaleFixtureAndLargePipeAndPartialCloneAndRecentStore() async throws {
        // 1. ScaleRepoFixture (1,500 commits -> exercises >64KB stdout/stdin without deadlock)
        let scale = try ScaleRepoFixture.create(commitCount: 1500)
        defer { scale.cleanup() }

        let reader = CLIGitReader()
        let identity = try await reader.resolveRepository(at: scale.repositoryURL)
        let snapshot = try await reader.buildSnapshot(
            for: identity,
            sessionID: UUID(),
            generation: 1,
            period: scale.period,
            selectedCommitOID: nil,
            maxFullStatCommits: nil
        )
        XCTAssertEqual(snapshot.commitsInRangeCount, 1500)
        XCTAssertEqual(snapshot.folderActivity.count, 8)
        XCTAssertEqual(snapshot.folderActivityCoverage, .complete)

        // 2. Partial clone offline missing object surfacing unsupportedPartialClone
        let tempRoot = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-partial-")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let originURL = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let seedURL = tempRoot.appendingPathComponent("seed", isDirectory: true)
        let partialURL = tempRoot.appendingPathComponent("partial", isDirectory: true)

        try FileManager.default.createDirectory(at: originURL, withIntermediateDirectories: true)
        try GitFixtureBuilder.runGit(in: originURL, args: ["init", "--bare", "-b", "main"])
        try GitFixtureBuilder.runGit(in: originURL, args: ["config", "uploadpack.allowFilter", "true"])

        try GitFixtureBuilder.initRepository(at: seedURL, initialBranch: "main")
        try GitFixtureBuilder.writeNewFile(in: seedURL, relativePath: "Big.txt", lineCount: 10, seed: "big")
        _ = try GitFixtureBuilder.commitAll(in: seedURL, message: "Commit 1", isoDate: "2026-11-24T10:00:00Z")
        try GitFixtureBuilder.writeNewFile(in: seedURL, relativePath: "Big.txt", lineCount: 20, seed: "big2")
        _ = try GitFixtureBuilder.commitAll(in: seedURL, message: "Commit 2", isoDate: "2026-11-25T10:00:00Z")
        try GitFixtureBuilder.runGit(in: seedURL, args: ["remote", "add", "origin", originURL.path])
        try GitFixtureBuilder.runGit(in: seedURL, args: ["push", "-u", "origin", "main"])

        try GitFixtureBuilder.runGit(args: ["clone", "--filter=blob:none", "--no-checkout", "file://\(originURL.path)", partialURL.path])
        do {
            _ = try await reader.resolveRepository(at: partialURL)
            XCTFail("Expected unsupportedPartialClone for partial clone with missing blobs")
        } catch let error as RepositoryOpenError {
            guard case .unsupportedPartialClone = error else {
                return XCTFail("Expected unsupportedPartialClone, got \(error)")
            }
        }

        // 3. RecentRepositoriesStore
        let suiteName = "GitLoomTests.RecentStore.\(UUID().uuidString)"
        let store = RecentRepositoriesStore(suiteName: suiteName, maxEntries: 3)
        store.clear()
        store.recordOpenedPath("/tmp/repo-a")
        store.recordOpenedPath("/tmp/repo-b")
        store.recordOpenedPath("/tmp/repo-c")
        store.recordOpenedPath("/tmp/repo-a")
        XCTAssertEqual(store.loadPaths(), ["/tmp/repo-a", "/tmp/repo-c", "/tmp/repo-b"])
        store.recordOpenedPath("/tmp/repo-d")
        XCTAssertEqual(store.loadPaths(), ["/tmp/repo-d", "/tmp/repo-a", "/tmp/repo-c"])
        store.removePath("/tmp/repo-a")
        XCTAssertEqual(store.loadPaths(), ["/tmp/repo-d", "/tmp/repo-c"])
        store.clear()
        XCTAssertTrue(store.loadPaths().isEmpty)
    }

    func testParsersAndCommandCancellation() async throws {
        // Pure NUL-delimited for-each-ref record (7 tokens per record without LF)
        let nulRefData = Data("refs/tags/v2.0\0v2.0\0tagobj\0commitobj\0\0\0\0".utf8)
        let refs = GitOutputParsers.parseForEachRef(nulRefData)
        XCTAssertEqual(refs.count, 1)
        XCTAssertEqual(refs.first?.targetOID, "commitobj")
        XCTAssertEqual(refs.first?.kind, .tag)

        // name-status -z with R, C, A, D, T merged with numstat -z
        let numstatData = Data("5\t2\t\0old/a.txt\0new/a.txt\03\t0\t\0src/c.txt\0dst/c.txt\01\t1\tdel.txt\00\t0\tlink.txt\0".utf8)
        let nameStatusData = Data("R100\0old/a.txt\0new/a.txt\0C090\0src/c.txt\0dst/c.txt\0D\0del.txt\0T\0link.txt\0".utf8)
        let merged = GitOutputParsers.mergeNumstat(
            GitOutputParsers.parseNumstatZ(numstatData),
            withNameStatus: GitOutputParsers.parseNameStatusZ(nameStatusData)
        )
        XCTAssertEqual(merged.count, 4)
        XCTAssertEqual(merged[0].changeKind, .renamed)
        XCTAssertEqual(merged[0].previousPath, "old/a.txt")
        XCTAssertEqual(merged[1].changeKind, .copied)
        XCTAssertEqual(merged[1].previousPath, "src/c.txt")
        XCTAssertEqual(merged[2].changeKind, .deleted)
        XCTAssertEqual(merged[3].changeKind, .typeChanged)

        // Pre-cancelled Task throws CancellationError immediately
        let runner = GitCommandRunner()
        let task = Task {
            try await runner.run(repoPath: "/tmp", args: ["version"])
        }
        task.cancel()
        do {
            _ = try await task.value
            // If task raced ahead of cancel(), that is also acceptable, so only verify no hang.
        } catch is CancellationError {
            // Expected cancellation path
        }
    }

    func testPostUnshallowDiffInvalidatesShallowCache_GL06() async throws {
        let root = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-unshallow-")
        defer { try? FileManager.default.removeItem(at: root) }

        let origin = root.appendingPathComponent("origin", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: origin, initialBranch: "main")
        try GitFixtureBuilder.writeNewFile(in: origin, relativePath: "src/A.swift", lineCount: 10, seed: "u1")
        _ = try GitFixtureBuilder.commitAll(in: origin, message: "Commit 1", isoDate: "2026-11-24T10:00:00Z")
        try GitFixtureBuilder.writeNewFile(in: origin, relativePath: "src/B.swift", lineCount: 12, seed: "u2")
        let c2 = try GitFixtureBuilder.commitAll(in: origin, message: "Commit 2", isoDate: "2026-11-25T10:00:00Z")
        try GitFixtureBuilder.writeNewFile(in: origin, relativePath: "src/C.swift", lineCount: 8, seed: "u3")
        _ = try GitFixtureBuilder.commitAll(in: origin, message: "Commit 3", isoDate: "2026-11-26T10:00:00Z")

        let shallowURL = root.appendingPathComponent("shallow", isDirectory: true)
        try GitFixtureBuilder.runGit(
            in: root,
            args: ["clone", "--depth", "2", "file://\(origin.path)", shallowURL.path]
        )

        let reader = CLIGitReader()
        let shallowIdentity = try await reader.resolveRepository(at: shallowURL)
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 20,
            endYear: 2026, endMonth: 11, endDay: 30,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let snap1 = try await reader.buildSnapshot(
            for: shallowIdentity,
            sessionID: UUID(),
            generation: 1,
            period: period,
            selectedCommitOID: c2,
            maxFullStatCommits: nil
        )
        let c2Shallow = try XCTUnwrap(snap1.commits.first(where: { $0.oid == c2 }))
        XCTAssertTrue(c2Shallow.isShallowBoundary)
        if case .unavailableShallowParent = snap1.commitDiffs[c2]?.comparison {
            // Expected while shallow
        } else {
            XCTFail("Expected unavailableShallowParent while shallow")
        }

        // Unshallow externally; same CLIGitReader instance must NOT return stale cached unavailable diff.
        try GitFixtureBuilder.runGit(in: shallowURL, args: ["fetch", "--unshallow"])
        let fullIdentity = try await reader.resolveRepository(at: shallowURL)
        XCTAssertFalse(fullIdentity.isShallowRepository)
        let snap2 = try await reader.buildSnapshot(
            for: fullIdentity,
            sessionID: UUID(),
            generation: 2,
            period: period,
            selectedCommitOID: c2,
            maxFullStatCommits: nil
        )
        let c2Full = try XCTUnwrap(snap2.commits.first(where: { $0.oid == c2 }))
        XCTAssertFalse(c2Full.isShallowBoundary)
        if case .parent = snap2.commitDiffs[c2]?.comparison {
            XCTAssertEqual(snap2.commitDiffs[c2]?.totalAdditions, 12)
        } else {
            XCTFail("Expected parent diff comparison after unshallow, got \(String(describing: snap2.commitDiffs[c2]?.comparison))")
        }
    }

    // MARK: - Read-only fingerprinting helper

    private func directoryFingerprint(at rootURL: URL) throws -> [String: String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else {
            return [:]
        }

        var map: [String: String] = [:]
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { continue }
            let data = try Data(contentsOf: item)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let relPath = item.path.replacingOccurrences(of: rootURL.path, with: "")
            map[relPath] = "\(digest)@\(mtime)"
        }
        return map
    }
}
