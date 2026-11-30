import Foundation
import XCTest
import GitLoomCore
import GitLoomTestSupport

@MainActor
final class GitReviewTests: XCTestCase {
    func testReaderOverridesRepositorySignatureAndSubmoduleSettings() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try GitFixtureBuilder.initRepository(at: fixture)
        try GitFixtureBuilder.runGit(in: fixture, args: ["config", "log.showSignature", "true"])
        try GitFixtureBuilder.runGit(in: fixture, args: ["config", "diff.submodule", "diff"])

        let runner = GitCommandRunner()
        let signature = try await runner.run(repoPath: fixture.path, args: ["config", "--get", "log.showSignature"])
        let submodule = try await runner.run(repoPath: fixture.path, args: ["config", "--get", "diff.submodule"])
        XCTAssertEqual(signature.exitCode, 0)
        XCTAssertEqual(signature.stdoutString, "false\n")
        XCTAssertEqual(submodule.exitCode, 0)
        XCTAssertEqual(submodule.stdoutString, "short\n")
        XCTAssertEqual(GitCommandRunner.mandatoryEnvironment["GIT_ALLOW_PROTOCOL"], "")
    }

    func testFileHistoryFollowsLiteralRenamesAcrossPeriodAndFromSelectedBranch() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try GitFixtureBuilder.initRepository(at: fixture)
        let original = "Source[one]/rename \u{03b1}\tfile.txt"
        let renamed = ":(literal)release[one]\nfile.txt"
        try write("original\n", at: original, in: fixture)
        let root = try GitFixtureBuilder.commitAll(
            in: fixture,
            message: "Initial\n\nFirst\u{1e}second",
            isoDate: "2025-01-01T00:00:00Z"
        )
        try GitFixtureBuilder.runGit(in: fixture, args: ["switch", "-c", "release"])
        try FileManager.default.moveItem(at: fixture.appendingPathComponent(original), to: fixture.appendingPathComponent(renamed))
        let rename = try GitFixtureBuilder.commitAll(in: fixture, message: "Rename to root", isoDate: "2025-01-02T00:00:00Z")
        try GitFixtureBuilder.runGit(in: fixture, args: ["switch", "main"])
        try write("unrelated\n", at: "Nested/deep.txt", in: fixture)
        _ = try GitFixtureBuilder.commitAll(in: fixture, message: "Nested only", isoDate: "2025-01-02T00:00:00Z")
        try write("bucket\n", at: "Root files/nested.txt", in: fixture)
        let rootBucket = try GitFixtureBuilder.commitAll(in: fixture, message: "Literal Root files folder", isoDate: "2025-01-03T00:00:00Z")

        let reader = CLIGitReader()
        let repo = try await reader.resolveRepository(at: fixture)
        let fromHead = try await reader.history(for: .file(renamed), in: repo, period: nil)
        XCTAssertTrue(fromHead.isEmpty)

        let fullHistory = try await reader.history(for: .fileAtCommit(renamed, oid: rename), in: repo, period: nil)
        XCTAssertEqual(fullHistory.map(\.oid), [rename, root])
        XCTAssertEqual(fullHistory.first?.parentOIDs, [root])
        XCTAssertEqual(fullHistory.last?.body, "First\u{1e}second")

        let firstDay = ReportingPeriod(
            startYear: 2025, startMonth: 1, startDay: 1,
            endYear: 2025, endMonth: 1, endDay: 1,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let historical = try await reader.history(for: .fileAtCommit(renamed, oid: rename), in: repo, period: firstDay)
        XCTAssertEqual(historical.map(\.oid), [root])

        let rootFiles = try await reader.history(for: .folder(""), in: repo, period: nil)
        let rootActivity = try await reader.history(for: .folderActivityRoot, in: repo, period: nil)
        let literalFolder = try await reader.history(for: .folder("Source[one]"), in: repo, period: firstDay)
        XCTAssertEqual(rootFiles.map(\.oid), [rename])
        XCTAssertEqual(Set(rootActivity.map(\.oid)), [rename, rootBucket])
        XCTAssertEqual(literalFolder.map(\.oid), [root])

        let rootRecord = try XCTUnwrap(fullHistory.last)
        let rootPatch = try await reader.patch(for: .commit(rootRecord, ChangedFileStat(path: original)), in: repo)
        XCTAssertEqual(rootPatch.status, .available)
        XCTAssertTrue(rootPatch.text.contains("+original"))

        let renameRecord = try XCTUnwrap(fullHistory.first)
        let renamePatch = try await reader.patch(
            for: .commit(renameRecord, ChangedFileStat(path: renamed, previousPath: original, changeKind: .renamed)), in: repo
        )
        XCTAssertTrue(renamePatch.text.contains("rename from "))
        XCTAssertTrue(renamePatch.text.contains("rename to "))
    }

    func testWorkingTreePatchDistinguishesStagedUnstagedBinaryAndOversizedFiles() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try GitFixtureBuilder.initRepository(at: fixture)
        let mixed = "mixed.txt"
        try write("*.txt filter=review\n", at: ".gitattributes", in: fixture)
        try write("original line\n", at: mixed, in: fixture)
        _ = try GitFixtureBuilder.commitAll(in: fixture, message: "Initial", isoDate: "2025-01-01T00:00:00Z")
        try write("staged line\n", at: mixed, in: fixture)
        try GitFixtureBuilder.runGit(in: fixture, args: ["add", mixed])
        try write("current line\n", at: mixed, in: fixture)
        try write("untracked line\n", at: "-", in: fixture)
        try Data([0, 1, 2]).write(to: fixture.appendingPathComponent("binary.bin"))
        try write(String(repeating: "large text line\n", count: FilePatch.byteLimit / 10), at: "large.txt", in: fixture)
        try GitFixtureBuilder.runGit(in: fixture, args: ["config", "filter.review.clean", "false"])
        try GitFixtureBuilder.runGit(in: fixture, args: ["config", "filter.review.required", "true"])

        let reader = CLIGitReader()
        let repo = try await reader.resolveRepository(at: fixture)
        let snapshot = try await reader.buildSnapshot(
            for: repo, sessionID: UUID(), generation: 1,
            period: .trailing(days: 7), selectedCommitOID: nil, maxFullStatCommits: nil
        )
        let entries = Dictionary(uniqueKeysWithValues: snapshot.workingTree.entries.map { ($0.path, $0) })
        let mixedEntry = try XCTUnwrap(entries[mixed])
        let untrackedEntry = try XCTUnwrap(entries["-"])
        let binaryEntry = try XCTUnwrap(entries["binary.bin"])
        let largeEntry = try XCTUnwrap(entries["large.txt"])
        let staged = try await reader.patch(for: .staged(mixedEntry), in: repo)
        let unstaged = try await reader.patch(for: .unstaged(mixedEntry), in: repo)
        let untracked = try await reader.patch(for: .unstaged(untrackedEntry), in: repo)
        let binary = try await reader.patch(for: .unstaged(binaryEntry), in: repo)
        let large = try await reader.patch(for: .unstaged(largeEntry), in: repo)

        XCTAssertEqual(staged.status, .available)
        XCTAssertTrue(staged.text.contains("-original line"))
        XCTAssertTrue(staged.text.contains("+staged line"))
        XCTAssertEqual(unstaged.status, .available)
        XCTAssertTrue(unstaged.text.contains("-staged line"))
        XCTAssertTrue(unstaged.text.contains("+current line"))
        XCTAssertEqual(untracked.status, .available)
        XCTAssertTrue(untracked.text.contains("+untracked line"))
        XCTAssertEqual(binary.status, .binary)
        XCTAssertEqual(large.status, .tooLarge(limitBytes: FilePatch.byteLimit))
        XCTAssertTrue(large.text.isEmpty)

        let checkout = try await reader.checkoutStatus(for: repo)
        XCTAssertEqual(checkout.head, snapshot.head)
        XCTAssertEqual(checkout.pendingPaths, entries.count)
        XCTAssertEqual(checkout.upstream, snapshot.upstreamStatus)
    }

    func testDirectRefComparisonPeelsTagsAndListsCommitsUniqueToEachSide() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        try GitFixtureBuilder.initRepository(at: fixture)
        try write("shared\n", at: "shared.txt", in: fixture)
        let root = try GitFixtureBuilder.commitAll(in: fixture, message: "Shared ancestor", isoDate: "2025-01-01T00:00:00Z")
        try GitFixtureBuilder.runGit(in: fixture, args: ["switch", "-c", "base"])
        try write("base only\n", at: "base.txt", in: fixture)
        let base = try GitFixtureBuilder.commitAll(in: fixture, message: "Add base file", isoDate: "2025-01-02T00:00:00Z")
        try GitFixtureBuilder.runGit(in: fixture, args: ["tag", "-a", "v1", "-m", "First release"])
        let tag = try GitFixtureBuilder.resolveCommitOID(in: fixture, rev: "refs/tags/v1")
        try GitFixtureBuilder.runGit(in: fixture, args: ["switch", "main"])
        try FileManager.default.moveItem(at: fixture.appendingPathComponent("shared.txt"), to: fixture.appendingPathComponent("renamed.txt"))
        let head = try GitFixtureBuilder.commitAll(in: fixture, message: "Rename shared file", isoDate: "2025-01-03T00:00:00Z")

        let reader = CLIGitReader()
        let repo = try await reader.resolveRepository(at: fixture)
        let comparison = try await reader.compare(
            ReviewRef(name: "v1", oid: tag),
            to: ReviewRef(name: "--display label", oid: head),
            in: repo
        )
        XCTAssertEqual(comparison.base.oid, base)
        XCTAssertEqual(comparison.head.oid, head)
        XCTAssertEqual(comparison.baseOnly.map(\.oid), [base])
        XCTAssertEqual(comparison.headOnly.map(\.oid), [head])
        XCTAssertEqual(comparison.headOnly.first?.parentOIDs, [root])
        XCTAssertEqual(comparison.baseOnlyCount, 1)
        XCTAssertEqual(comparison.headOnlyCount, 1)
        XCTAssertFalse(comparison.isShallow)
        XCTAssertEqual(comparison.files.first { $0.path == "base.txt" }?.changeKind, .deleted)
        XCTAssertEqual(comparison.files.first { $0.path == "renamed.txt" }?.previousPath, "shared.txt")

        do {
            _ = try await reader.compare(ReviewRef(name: "v1", oid: "HEAD"), to: comparison.head, in: repo)
            XCTFail("Expected an invalid object ID error")
        } catch let error as GitReviewError {
            XCTAssertEqual(error, .invalidObjectID)
        }
    }

    func testLinkedWorktreeOpensWithWhitespaceAndNewlineInItsPath() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        let source = fixture.appendingPathComponent("source \n", isDirectory: true)
        let checkout = fixture.appendingPathComponent("worktree\nwith trailing space ", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: source)
        try write("initial\n", at: "main.txt", in: source)
        let oid = try GitFixtureBuilder.commitAll(in: source, message: "Initial", isoDate: "2025-01-01T00:00:00Z")
        try GitFixtureBuilder.runGit(in: source, args: ["worktree", "add", "--detach", checkout.path])

        let reader = CLIGitReader()
        let repo = try await reader.resolveRepository(at: checkout)
        XCTAssertEqual(repo.workingTreePath, checkout.resolvingSymlinksInPath().path)
        XCTAssertEqual(repo.commonGitDirPath, source.appendingPathComponent(".git").resolvingSymlinksInPath().path)
        XCTAssertTrue(repo.isLinkedWorktree)
        let status = try await reader.checkoutStatus(for: repo)
        XCTAssertEqual(status.head, .detached(oid: oid))
    }

    func testMergePreviewUsesFirstParentAndShallowPreviewExplainsMissingParent() async throws {
        let fixture = try GitFixtureBuilder.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: fixture) }
        let source = fixture.appendingPathComponent("source")
        try GitFixtureBuilder.initRepository(at: source)
        try write("initial\n", at: "main.txt", in: source)
        _ = try GitFixtureBuilder.commitAll(in: source, message: "Initial", isoDate: "2025-01-01T00:00:00Z")
        try GitFixtureBuilder.runGit(in: source, args: ["switch", "-c", "topic"])
        try write("topic content\n", at: "topic.txt", in: source)
        _ = try GitFixtureBuilder.commitAll(in: source, message: "Add topic", isoDate: "2025-01-02T00:00:00Z")
        try GitFixtureBuilder.runGit(in: source, args: ["switch", "main"])
        let merge = try GitFixtureBuilder.mergeNoFF(in: source, branch: "topic", message: "Merge topic", isoDate: "2025-01-03T00:00:00Z")

        let reader = CLIGitReader()
        let repo = try await reader.resolveRepository(at: source)
        let base = try GitFixtureBuilder.resolveCommitOID(in: source, rev: "HEAD^1")
        let comparison = try await reader.compare(ReviewRef(name: "Base", oid: base), to: ReviewRef(name: "Merge", oid: merge), in: repo)
        let mergeRecord = try XCTUnwrap(comparison.headOnly.first { $0.oid == merge })
        let patch = try await reader.patch(for: .commit(mergeRecord, ChangedFileStat(path: "topic.txt")), in: repo)
        XCTAssertTrue(mergeRecord.isMerge)
        XCTAssertTrue(patch.text.contains("+topic content"))

        let shallowURL = fixture.appendingPathComponent("shallow")
        try GitFixtureBuilder.runGit(args: ["clone", "--depth", "1", source.absoluteString, shallowURL.path])
        let shallow = try await reader.resolveRepository(at: shallowURL)
        let shallowHistory = try await reader.history(for: .file("topic.txt"), in: shallow, period: nil)
        let boundary = try XCTUnwrap(shallowHistory.first)
        XCTAssertTrue(boundary.isShallowBoundary)
        let shallowPatch = try await reader.patch(for: .commit(boundary, ChangedFileStat(path: "topic.txt")), in: shallow)
        guard case .unavailable(let reason) = shallowPatch.status else {
            return XCTFail("Expected unavailable shallow patch")
        }
        XCTAssertTrue(reason.contains("shallow clone"))
        let sameRef = ReviewRef(name: "Merge", oid: merge)
        let shallowComparison = try await reader.compare(sameRef, to: sameRef, in: shallow)
        XCTAssertTrue(shallowComparison.isShallow)
    }

    private func write(_ contents: String, at path: String, in fixture: URL) throws {
        let file = fixture.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }
}
