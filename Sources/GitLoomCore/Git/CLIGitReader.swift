import Foundation

/// Read-only Git inspection implementation backed by `/usr/bin/git` CLI and NUL-delimited parsers.
public final class CLIGitReader: GitReading, Sendable {
    private let runner: GitCommandRunner
    private let cache: CommitStatsCache

    public init(
        runner: GitCommandRunner = GitCommandRunner(),
        cache: CommitStatsCache = CommitStatsCache()
    ) {
        self.runner = runner
        self.cache = cache
    }

    public convenience init(gitExecutablePath: String) {
        self.init(runner: GitCommandRunner(gitExecutablePath: gitExecutablePath))
    }

    // MARK: - GitReading

    public func resolveRepository(at url: URL) async throws -> RepositoryIdentity {
        try Task.checkCancellation()
        try runner.validateExecutable()

        let candidateURL = url.standardizedFileURL
        let fm = FileManager.default
        var isDirectory: ObjCBool = false

        guard fm.fileExists(atPath: candidateURL.path, isDirectory: &isDirectory) else {
            throw RepositoryOpenError.folderNotFound(path: candidateURL.path)
        }
        guard isDirectory.boolValue else {
            throw RepositoryOpenError.notAGitRepository(path: candidateURL.path)
        }

        // Verify read permission reliably even under POSIX chmod 000.
        do {
            _ = try fm.contentsOfDirectory(atPath: candidateURL.path)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                throw RepositoryOpenError.permissionDenied(path: candidateURL.path)
            }
            if error.domain == NSPOSIXErrorDomain && error.code == Int(EACCES) {
                throw RepositoryOpenError.permissionDenied(path: candidateURL.path)
            }
            if !fm.isReadableFile(atPath: candidateURL.path) {
                throw RepositoryOpenError.permissionDenied(path: candidateURL.path)
            }
        }

        async let topLevelResult = readRepositoryValue("--show-toplevel", at: candidateURL)
        async let gitDirResult = readRepositoryValue("--git-dir", at: candidateURL)
        async let commonDirResult = readRepositoryValue("--git-common-dir", at: candidateURL)
        async let shallowResult = readRepositoryValue("--is-shallow-repository", at: candidateURL)
        let (topLevel, gitDir, commonDir, shallow) = try await (topLevelResult, gitDirResult, commonDirResult, shallowResult)

        if let revParse = [topLevel, gitDir, commonDir, shallow].first(where: { $0.exitCode != 0 }) {
            let err = revParse.stderrString
            let lower = err.lowercased()
            if lower.contains("permission denied") || lower.contains("operation not permitted") {
                throw RepositoryOpenError.permissionDenied(path: candidateURL.path)
            }
            if lower.contains("not a git repository") {
                throw RepositoryOpenError.notAGitRepository(path: candidateURL.path)
            }
            throw RepositoryOpenError.corruptedRepository(details: err.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let values = [topLevel, gitDir, commonDir, shallow].map { result in
            let data = result.stdout
            return String(decoding: data.last == 0x0A ? data.dropLast() : data[...], as: UTF8.self)
        }
        guard values.allSatisfy({ !$0.isEmpty }) else {
            throw RepositoryOpenError.corruptedRepository(
                details: "Unexpected rev-parse output for \(candidateURL.path)"
            )
        }

        let workingTreePath = resolvePath(values[0], relativeTo: candidateURL)
        let gitDirPath = resolvePath(values[1], relativeTo: candidateURL)
        let commonGitDirPath = resolvePath(values[2], relativeTo: candidateURL)
        let isShallowRepository = (values[3] == "true")
        let isLinkedWorktree = (gitDirPath != commonGitDirPath)
        let displayName = URL(fileURLWithPath: workingTreePath).lastPathComponent

        let identity = RepositoryIdentity(
            workingTreePath: workingTreePath,
            gitDirPath: gitDirPath,
            commonGitDirPath: commonGitDirPath,
            displayName: displayName,
            isLinkedWorktree: isLinkedWorktree,
            isShallowRepository: isShallowRepository
        )

        // Check for offline partial clone with missing promisor objects.
        if try await hasPromisorConfiguration(in: workingTreePath) {
            try await verifyNoMissingPromisorObjects(in: workingTreePath)
        }

        return identity
    }

    public func buildSnapshot(
        for repository: RepositoryIdentity,
        sessionID: UUID,
        generation: UInt64,
        period: ReportingPeriod,
        selectedCommitOID: String?,
        maxFullStatCommits: Int?
    ) async throws -> RepositorySnapshot {
        try Task.checkCancellation()

        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)

        // 1. Read HEAD state.
        let head = try await readHeadState(in: repository, hasPromisor: hasPromisor)

        // 2. Read refs (branches, remotes, tags).
        let parsedRefs = try await readAllRefs(in: repository, hasPromisor: hasPromisor)

        let localBranchRefs = parsedRefs.filter { $0.kind == .localBranch }
        let tagRefs = parsedRefs.filter { $0.kind == .tag }

        let attachedBranchFullRef: String?
        if case .attached(let branchName, _) = head {
            attachedBranchFullRef = "refs/heads/\(branchName)"
        } else {
            attachedBranchFullRef = nil
        }

        let localBranchTips: [RefBadge] = localBranchRefs.compactMap { ref in
            ref.toRefBadge(isCurrentHead: ref.fullRefName == attachedBranchFullRef)
        }
        let tags: [RefBadge] = tagRefs.compactMap { $0.toRefBadge(isCurrentHead: false) }

        // 3. Compute local upstream status.
        let upstreamStatus = try await computeUpstreamStatus(
            head: head,
            localBranchRefs: localBranchRefs,
            in: repository,
            hasPromisor: hasPromisor
        )

        // 4. Read shallow boundary commit parents (if shallow).
        var shallowParentsByOID: [String: Set<String>] = [:]
        var notices: [UnavailableNotice] = []
        if repository.isShallowRepository {
            shallowParentsByOID = try await readShallowBoundaryParents(in: repository)
            if !shallowParentsByOID.isEmpty {
                let count = shallowParentsByOID.count
                notices.append(
                    UnavailableNotice(
                        code: "shallow-history",
                        message: "Shallow clone boundary reached at \(count) commit\(count == 1 ? "" : "s"); earlier parent history is unavailable."
                    )
                )
            }
        }

        // 5. Traverse reachable commits from all local branch tips + detached HEAD.
        var traversalTips: [String] = []
        var seenTips = Set<String>()
        for branch in localBranchTips {
            if seenTips.insert(branch.targetOID).inserted {
                traversalTips.append(branch.targetOID)
            }
        }
        if case .detached(let oid) = head, seenTips.insert(oid).inserted {
            traversalTips.append(oid)
        }

        var allCommits: [CommitRecord] = []
        if !traversalTips.isEmpty {
            let logInput = (traversalTips.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data()
            let logResult = try await runChecked(
                repoPath: repository.workingTreePath,
                args: [
                    "log",
                    "--parents",
                    "-z",
                    "--topo-order",
                    "--stdin",
                    GitOutputParsers.commitLogFormat
                ],
                stdinData: logInput,
                hasPromisor: hasPromisor
            )
            let rawCommits = GitOutputParsers.parseCommitLog(
                logResult.stdout,
                shallowParentsByOID: shallowParentsByOID
            )

            // Index badges by targetOID.
            var badgesByOID: [String: [RefBadge]] = [:]
            for badge in localBranchTips {
                badgesByOID[badge.targetOID, default: []].append(badge)
            }
            for badge in tags {
                badgesByOID[badge.targetOID, default: []].append(badge)
            }
            if case .detached(let oid) = head {
                let headBadge = RefBadge(
                    name: "HEAD",
                    fullRefName: "HEAD",
                    targetOID: oid,
                    kind: .head,
                    isCurrentHead: true
                )
                badgesByOID[oid, default: []].append(headBadge)
            }

            allCommits = rawCommits.map { commit in
                let attachedBadges = badgesByOID[commit.oid] ?? []
                guard !attachedBadges.isEmpty else { return commit }
                return CommitRecord(
                    oid: commit.oid,
                    shortOID: commit.shortOID,
                    parentOIDs: commit.parentOIDs,
                    unavailableShallowParentOIDs: commit.unavailableShallowParentOIDs,
                    isShallowBoundary: commit.isShallowBoundary,
                    isMerge: commit.isMerge,
                    isTrueRoot: commit.isTrueRoot,
                    subject: commit.subject,
                    body: commit.body,
                    authorName: commit.authorName,
                    authorEmail: commit.authorEmail,
                    authorDate: commit.authorDate,
                    committerName: commit.committerName,
                    committerEmail: commit.committerEmail,
                    committerDate: commit.committerDate,
                    refBadges: attachedBadges
                )
            }
        }

        let commitsByOID = Dictionary(uniqueKeysWithValues: allCommits.map { ($0.oid, $0) })

        let localBranchTipsInRangeCount = localBranchTips.reduce(into: 0) { count, badge in
            if let tipCommit = commitsByOID[badge.targetOID],
               period.containsCommitterDate(tipCommit.committerDate) {
                count += 1
            }
        }

        let commitsInRange = allCommits.filter { period.containsCommitterDate($0.committerDate) }
        let mergesInRangeCount = commitsInRange.filter(\.isMerge).count

        // 6. Compute folder activity across non-merge, non-shallow-boundary commits in range.
        let eligibleForFolderStats = commitsInRange.filter { !$0.isMerge && !$0.isShallowBoundary }
        let totalEligible = eligibleForFolderStats.count

        let commitsToStat: [CommitRecord]
        let coverage: CalculationCoverage
        if let maxFullStatCommits, maxFullStatCommits < totalEligible {
            let clamped = max(0, maxFullStatCommits)
            commitsToStat = Array(eligibleForFolderStats.prefix(clamped))
            coverage = .partial(processedCommits: commitsToStat.count, totalCommits: totalEligible)
            notices.append(
                UnavailableNotice(
                    code: "partial-folder-activity",
                    message: "Folder activity covers \(commitsToStat.count) of \(totalEligible) non-merge commits in range."
                )
            )
        } else {
            commitsToStat = eligibleForFolderStats
            coverage = .complete
        }

        let folderActivity = try await computeFolderActivity(
            for: commitsToStat,
            in: repository,
            hasPromisor: hasPromisor
        )

        // 7. Read working-tree summary.
        let workingTree = try await readWorkingTreeSummary(
            in: repository,
            head: head,
            hasPromisor: hasPromisor
        )

        // 8. Pre-populate selected (or default HEAD/top) commit diff if available.
        var commitDiffs: [String: CommitDiffSummary] = [:]
        let targetDiffOID = selectedCommitOID ?? head.currentOID ?? commitsInRange.first?.oid
        if let targetDiffOID, let targetCommit = commitsByOID[targetDiffOID] {
            let diff = try await diffSummary(for: targetCommit, in: repository)
            commitDiffs[targetCommit.oid] = diff
        }

        return RepositorySnapshot(
            sessionID: sessionID,
            generation: generation,
            capturedAt: Date(),
            repository: repository,
            period: period,
            head: head,
            upstreamStatus: upstreamStatus,
            localBranchTips: localBranchTips,
            localBranchTipsInRangeCount: localBranchTipsInRangeCount,
            tags: tags,
            commits: commitsInRange,
            commitsInRangeCount: commitsInRange.count,
            mergesInRangeCount: mergesInRangeCount,
            latestCommitDate: allCommits.map(\.committerDate).max(),
            folderActivity: folderActivity,
            folderActivityCoverage: coverage,
            workingTree: workingTree,
            commitDiffs: commitDiffs,
            unavailableNotices: notices
        )
    }

    public func diffSummary(
        for commit: CommitRecord,
        in repository: RepositoryIdentity
    ) async throws -> CommitDiffSummary {
        try Task.checkCancellation()

        let comparisonPolicy: String
        if commit.isShallowBoundary {
            let missingParent = commit.unavailableShallowParentOIDs.sorted().first ?? commit.oid
            comparisonPolicy = "shallow:\(missingParent)"
        } else if commit.isTrueRoot {
            comparisonPolicy = "root-empty-tree"
        } else if commit.isMerge, let firstParent = commit.parentOIDs.first {
            comparisonPolicy = "first-parent:\(firstParent):\(commit.parentOIDs.count)"
        } else if let parent = commit.parentOIDs.first {
            comparisonPolicy = "parent:\(parent)"
        } else {
            comparisonPolicy = "root-empty-tree"
        }

        if let cached = await cache.cachedDiffSummary(
            for: commit.oid,
            commonGitDirPath: repository.commonGitDirPath,
            comparisonPolicy: comparisonPolicy
        ) {
            return cached
        }

        if commit.isShallowBoundary {
            let missingParent = commit.unavailableShallowParentOIDs.sorted().first ?? commit.oid
            let summary = CommitDiffSummary(
                commitOID: commit.oid,
                comparison: .unavailableShallowParent(oid: missingParent),
                files: []
            )
            await cache.storeDiffSummary(
                summary,
                commonGitDirPath: repository.commonGitDirPath,
                comparisonPolicy: comparisonPolicy
            )
            return summary
        }

        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)

        let comparison: ComparisonBasis
        let numstatArgs: [String]
        let nameStatusArgs: [String]

        if commit.isTrueRoot {
            comparison = .rootEmptyTree
            numstatArgs = [
                "diff-tree", "--no-commit-id", "-r", "--root", "-M",
                "--no-ext-diff", "--no-textconv", "--numstat", "-z", commit.oid
            ]
            nameStatusArgs = [
                "diff-tree", "--no-commit-id", "-r", "--root", "-M",
                "--no-ext-diff", "--no-textconv", "--name-status", "-z", commit.oid
            ]
        } else if commit.isMerge, let firstParent = commit.parentOIDs.first {
            comparison = .firstParentOfMerge(oid: firstParent, totalParents: commit.parentOIDs.count)
            numstatArgs = [
                "diff", "-M", "--no-ext-diff", "--no-textconv", "--numstat", "-z",
                firstParent, commit.oid
            ]
            nameStatusArgs = [
                "diff", "-M", "--no-ext-diff", "--no-textconv", "--name-status", "-z",
                firstParent, commit.oid
            ]
        } else if let parent = commit.parentOIDs.first {
            comparison = .parent(oid: parent)
            numstatArgs = [
                "diff", "-M", "--no-ext-diff", "--no-textconv", "--numstat", "-z",
                parent, commit.oid
            ]
            nameStatusArgs = [
                "diff", "-M", "--no-ext-diff", "--no-textconv", "--name-status", "-z",
                parent, commit.oid
            ]
        } else {
            comparison = .rootEmptyTree
            numstatArgs = [
                "diff-tree", "--no-commit-id", "-r", "--root", "-M",
                "--no-ext-diff", "--no-textconv", "--numstat", "-z", commit.oid
            ]
            nameStatusArgs = [
                "diff-tree", "--no-commit-id", "-r", "--root", "-M",
                "--no-ext-diff", "--no-textconv", "--name-status", "-z", commit.oid
            ]
        }

        async let numstatResult = runChecked(
            repoPath: repository.workingTreePath,
            args: numstatArgs,
            hasPromisor: hasPromisor
        )
        async let nameStatusResult = runChecked(
            repoPath: repository.workingTreePath,
            args: nameStatusArgs,
            hasPromisor: hasPromisor
        )

        let numstats = try GitOutputParsers.parseNumstatZ(await numstatResult.stdout)
        let nameStatuses = try GitOutputParsers.parseNameStatusZ(await nameStatusResult.stdout)
        let mergedFiles = GitOutputParsers.mergeNumstat(numstats, withNameStatus: nameStatuses)

        let summary = CommitDiffSummary(
            commitOID: commit.oid,
            comparison: comparison,
            files: mergedFiles
        )
        await cache.storeDiffSummary(
            summary,
            commonGitDirPath: repository.commonGitDirPath,
            comparisonPolicy: comparisonPolicy
        )
        return summary
    }

    /// Reads the status needed for a local worktree overview without scanning history or running diffs.
    public func checkoutStatus(
        for repository: RepositoryIdentity
    ) async throws -> (head: HeadState, pendingPaths: Int, upstream: UpstreamStatus) {
        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)
        async let headResult = readHeadState(in: repository, hasPromisor: hasPromisor)
        async let refsResult = readAllRefs(in: repository, hasPromisor: hasPromisor)
        async let entriesResult = readWorkingTreeEntries(in: repository, hasPromisor: hasPromisor)
        let (head, refs, entries) = try await (headResult, refsResult, entriesResult)
        let upstream = try await computeUpstreamStatus(
            head: head,
            localBranchRefs: refs.filter { $0.kind == .localBranch },
            in: repository,
            hasPromisor: hasPromisor
        )
        return (head, entries.count, upstream)
    }

    // MARK: - Internal helpers

    private func readRepositoryValue(_ field: String, at candidateURL: URL) async throws -> GitExecutionResult {
        try await runner.run(repoPath: candidateURL.path, args: ["rev-parse", "--path-format=absolute", field])
    }

    private func resolvePath(_ rawPath: String, relativeTo baseURL: URL) -> String {
        let candidate: URL
        if rawPath.hasPrefix("/") {
            candidate = URL(fileURLWithPath: rawPath)
        } else {
            candidate = baseURL.appendingPathComponent(rawPath)
        }
        return candidate.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func hasPromisorConfiguration(in repoPath: String) async throws -> Bool {
        let extResult = try await runner.run(
            repoPath: repoPath,
            args: ["config", "--get-all", "extensions.partialclone"]
        )
        if extResult.exitCode == 0 && !extResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        let remotePromisor = try await runner.run(
            repoPath: repoPath,
            args: ["config", "--get-regexp", "^remote\\..*\\.promisor$"]
        )
        if remotePromisor.exitCode == 0 && remotePromisor.stdoutString.lowercased().contains("true") {
            return true
        }
        return false
    }

    private func verifyNoMissingPromisorObjects(in repoPath: String) async throws {
        // With GIT_NO_LAZY_FETCH=1, checking missing objects across local refs surfaces any absent promisor object.
        let refsResult = try await runner.run(
            repoPath: repoPath,
            args: ["for-each-ref", "--format=%(objectname)"]
        )
        let hasRefs = !refsResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasRefs {
            let check = try await runner.run(
                repoPath: repoPath,
                args: ["rev-list", "--objects", "--missing=error", "--all"]
            )
            if check.exitCode != 0 {
                let err = check.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                throw RepositoryOpenError.unsupportedPartialClone(
                    details: err.isEmpty ? "Partial clone is missing objects offline." : err
                )
            }
        }
    }

    private func readHeadState(
        in repository: RepositoryIdentity,
        hasPromisor: Bool
    ) async throws -> HeadState {
        let symResult = try await runner.run(
            repoPath: repository.workingTreePath,
            args: ["symbolic-ref", "-q", "--short", "HEAD"]
        )
        let headOIDResult = try await runner.run(
            repoPath: repository.workingTreePath,
            args: ["rev-parse", "--verify", "-q", "HEAD"]
        )

        let oid = headOIDResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

        if symResult.exitCode == 0 {
            let branchName = symResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if headOIDResult.exitCode == 0 && !oid.isEmpty {
                return .attached(branchName: branchName, oid: oid)
            } else {
                return .unborn(branchName: branchName)
            }
        } else {
            if headOIDResult.exitCode == 0 && !oid.isEmpty {
                return .detached(oid: oid)
            }
            // Fallback check for unborn HEAD with non-short symbolic ref
            let fullSym = try await runner.run(
                repoPath: repository.workingTreePath,
                args: ["symbolic-ref", "-q", "HEAD"]
            )
            if fullSym.exitCode == 0 {
                let refName = fullSym.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
                let shortName = refName.hasPrefix("refs/heads/")
                    ? String(refName.dropFirst("refs/heads/".count))
                    : refName
                return .unborn(branchName: shortName)
            }

            let details = headOIDResult.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if hasPromisor && isMissingObjectError(details) {
                throw RepositoryOpenError.unsupportedPartialClone(details: details)
            }
            throw RepositoryOpenError.corruptedRepository(
                details: details.isEmpty ? "HEAD could not be resolved" : details
            )
        }
    }

    private func readAllRefs(
        in repository: RepositoryIdentity,
        hasPromisor: Bool
    ) async throws -> [ParsedRefRecord] {
        let result = try await runChecked(
            repoPath: repository.workingTreePath,
            args: [
                "for-each-ref",
                "--format=%(refname)%00%(refname:short)%00%(objectname)%00%(*objectname)%00%(upstream)%00%(upstream:short)%00%(upstream:track)",
                "refs/heads",
                "refs/remotes",
                "refs/tags"
            ],
            hasPromisor: hasPromisor
        )
        return GitOutputParsers.parseForEachRef(result.stdout)
    }

    private func computeUpstreamStatus(
        head: HeadState,
        localBranchRefs: [ParsedRefRecord],
        in repository: RepositoryIdentity,
        hasPromisor: Bool
    ) async throws -> UpstreamStatus {
        switch head {
        case .unborn:
            return .unbornHead
        case .detached:
            return .detachedHead
        case .attached(let branchName, _):
            let fullName = "refs/heads/\(branchName)"
            guard let branchRef = localBranchRefs.first(where: { $0.fullRefName == fullName }),
                  !branchRef.upstreamFullRef.isEmpty else {
                return .noConfiguredUpstream
            }

            let upstreamFull = branchRef.upstreamFullRef
            let upstreamDisplay = branchRef.upstreamShortName.isEmpty ? upstreamFull : branchRef.upstreamShortName

            let verify = try await runner.run(
                repoPath: repository.workingTreePath,
                args: ["show-ref", "--verify", "--quiet", upstreamFull]
            )
            if verify.exitCode != 0 {
                return .missingUpstreamRef(upstreamName: upstreamDisplay)
            }

            let countResult = try await runChecked(
                repoPath: repository.workingTreePath,
                args: ["rev-list", "--left-right", "--count", "HEAD...\(upstreamFull)"],
                hasPromisor: hasPromisor
            )
            let parts = countResult.stdoutString
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isWhitespace)
            guard parts.count == 2,
                  let ahead = Int(parts[0]),
                  let behind = Int(parts[1]) else {
                return .missingUpstreamRef(upstreamName: upstreamDisplay)
            }

            switch (ahead, behind) {
            case (0, 0):
                return .inSync(upstreamName: upstreamDisplay)
            case (let a, 0) where a > 0:
                return .ahead(upstreamName: upstreamDisplay, count: a)
            case (0, let b) where b > 0:
                return .behind(upstreamName: upstreamDisplay, count: b)
            default:
                return .diverged(upstreamName: upstreamDisplay, ahead: ahead, behind: behind)
            }
        }
    }

    private func readShallowBoundaryParents(
        in repository: RepositoryIdentity
    ) async throws -> [String: Set<String>] {
        let shallowURL = URL(fileURLWithPath: repository.commonGitDirPath).appendingPathComponent("shallow")
        guard FileManager.default.fileExists(atPath: shallowURL.path),
              let content = try? String(contentsOf: shallowURL, encoding: .utf8) else {
            return [:]
        }

        let boundaryOIDs = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var result: [String: Set<String>] = [:]
        for oid in boundaryOIDs {
            let catFile = try await runner.run(
                repoPath: repository.workingTreePath,
                args: ["cat-file", "commit", oid]
            )
            if catFile.exitCode == 0 {
                let parents = GitOutputParsers.parseCatFileCommitParents(catFile.stdout)
                if !parents.isEmpty {
                    result[oid] = parents
                }
            }
        }
        return result
    }

    private func computeFolderActivity(
        for commits: [CommitRecord],
        in repository: RepositoryIdentity,
        hasPromisor: Bool
    ) async throws -> [FolderActivityStat] {
        guard !commits.isEmpty else { return [] }

        let oids = commits.map(\.oid)
        let (hits, misses) = await cache.cachedNumstats(
            for: oids,
            commonGitDirPath: repository.commonGitDirPath
        )

        var statsByOID = hits
        if !misses.isEmpty {
            let stdinData = (misses.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data()
            let batchResult = try await runChecked(
                repoPath: repository.workingTreePath,
                args: [
                    "log",
                    "--no-walk",
                    "--stdin",
                    "--root",
                    "-M",
                    "--no-ext-diff",
                    "--no-textconv",
                    "--numstat",
                    "-z",
                    "--format=%x1e%H%x00"
                ],
                stdinData: stdinData,
                hasPromisor: hasPromisor
            )
            let parsedBatch = GitOutputParsers.parseBatchedNumstatLog(batchResult.stdout)
            await cache.storeNumstats(parsedBatch, commonGitDirPath: repository.commonGitDirPath)
            for (oid, fileStats) in parsedBatch {
                statsByOID[oid] = fileStats
            }
        }

        struct FolderAccumulator {
            var additions: Int = 0
            var deletions: Int = 0
            var touchedPaths: Set<String> = []
            var binaryPaths: Set<String> = []
        }

        var accumulators: [String: FolderAccumulator] = [:]
        for commit in commits {
            let fileStats = statsByOID[commit.oid] ?? []
            for file in fileStats {
                let bucket = file.folderBucket
                var acc = accumulators[bucket] ?? FolderAccumulator()
                acc.touchedPaths.insert(file.path)
                if file.isBinary {
                    acc.binaryPaths.insert(file.path)
                } else {
                    acc.additions += file.additions ?? 0
                    acc.deletions += file.deletions ?? 0
                }
                accumulators[bucket] = acc
            }
        }

        return accumulators.map { folderName, acc in
            FolderActivityStat(
                folderName: folderName,
                additions: acc.additions,
                deletions: acc.deletions,
                touchedFilesCount: acc.touchedPaths.count,
                binaryFilesCount: acc.binaryPaths.count
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalChangedLines != rhs.totalChangedLines {
                return lhs.totalChangedLines > rhs.totalChangedLines
            }
            return lhs.folderName < rhs.folderName
        }
    }

    private func readWorkingTreeSummary(
        in repository: RepositoryIdentity,
        head: HeadState,
        hasPromisor: Bool
    ) async throws -> WorkingTreeSummary {
        let observedAt = Date()
        let configuration = try await workingTreeConfiguration(in: repository)
        let rawEntries = try await readWorkingTreeEntries(
            in: repository,
            hasPromisor: hasPromisor,
            configuration: configuration
        )
        guard !rawEntries.isEmpty else {
            return WorkingTreeSummary(observedAt: observedAt, entries: [])
        }

        struct DiffKey: Hashable {
            let previousPath: String?
            let path: String
        }

        var numstatsByExact = [DiffKey: ChangedFileStat]()
        var numstatsByPath = [String: ChangedFileStat]()

        if case .unborn = head {
            async let cachedRes = runChecked(
                repoPath: repository.workingTreePath,
                args: ["diff", "-M", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--numstat", "-z", "--cached"],
                hasPromisor: hasPromisor,
                configuration: configuration
            )
            async let worktreeRes = runChecked(
                repoPath: repository.workingTreePath,
                args: ["diff", "-M", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--numstat", "-z"],
                hasPromisor: hasPromisor,
                configuration: configuration
            )
            let combined = try GitOutputParsers.parseNumstatZ(await cachedRes.stdout)
                + GitOutputParsers.parseNumstatZ(await worktreeRes.stdout)

            for stat in combined {
                let exact = DiffKey(previousPath: stat.previousPath, path: stat.path)
                if let existing = numstatsByExact[exact] {
                    let isBin = existing.isBinary || stat.isBinary
                    numstatsByExact[exact] = ChangedFileStat(
                        path: stat.path,
                        previousPath: stat.previousPath,
                        changeKind: stat.changeKind,
                        isBinary: isBin,
                        additions: isBin ? nil : ((existing.additions ?? 0) + (stat.additions ?? 0)),
                        deletions: isBin ? nil : ((existing.deletions ?? 0) + (stat.deletions ?? 0))
                    )
                } else {
                    numstatsByExact[exact] = stat
                }
                numstatsByPath[stat.path] = numstatsByExact[exact]
            }
        } else {
            let diffRes = try await runChecked(
                repoPath: repository.workingTreePath,
                args: ["diff", "-M", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--numstat", "-z", "HEAD"],
                hasPromisor: hasPromisor,
                configuration: configuration
            )
            for stat in GitOutputParsers.parseNumstatZ(diffRes.stdout) {
                numstatsByExact[DiffKey(previousPath: stat.previousPath, path: stat.path)] = stat
                numstatsByPath[stat.path] = stat
            }
        }

        let enrichedEntries = rawEntries.map { entry -> WorkingTreeEntry in
            guard !entry.isUntracked else { return entry }
            let stat = numstatsByExact[DiffKey(previousPath: entry.originalPath, path: entry.path)]
                ?? numstatsByPath[entry.path]
            guard let stat else { return entry }
            return WorkingTreeEntry(
                path: entry.path,
                originalPath: entry.originalPath,
                isStaged: entry.isStaged,
                isUnstaged: entry.isUnstaged,
                isUntracked: entry.isUntracked,
                isConflicted: entry.isConflicted,
                stagedStatusCode: entry.stagedStatusCode,
                unstagedStatusCode: entry.unstagedStatusCode,
                isBinary: stat.isBinary,
                additions: stat.additions,
                deletions: stat.deletions
            )
        }

        return WorkingTreeSummary(observedAt: observedAt, entries: enrichedEntries)
    }

    private func readWorkingTreeEntries(
        in repository: RepositoryIdentity,
        hasPromisor: Bool,
        configuration: [String: String]? = nil
    ) async throws -> [WorkingTreeEntry] {
        let config: [String: String]
        if let configuration {
            config = configuration
        } else {
            config = try await workingTreeConfiguration(in: repository)
        }
        let status = try await runChecked(
            repoPath: repository.workingTreePath,
            // Inspect gitlinks without scanning submodule working trees with their own Git configuration.
            args: ["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=dirty"],
            hasPromisor: hasPromisor,
            configuration: config
        )
        return GitOutputParsers.parseStatusPorcelainV2Z(status.stdout)
    }

    private func workingTreeConfiguration(in repository: RepositoryIdentity) async throws -> [String: String] {
        // Git can run clean filters for worktree comparisons even with external diffs and textconv disabled.
        let configured = try await runChecked(
            repoPath: repository.workingTreePath,
            args: ["config", "--null", "--name-only", "--get-regexp", #"^filter\..*\.(clean|process|required)$"#],
            hasPromisor: false,
            acceptedExitCodes: [0, 1]
        )
        var disabled: [String: String] = [:]
        for token in configured.stdout.split(separator: 0) {
            let key = String(decoding: token, as: UTF8.self)
            guard let separator = key.lastIndex(of: ".") else { continue }
            let driver = key[..<separator]
            disabled["\(driver).clean"] = ""
            disabled["\(driver).process"] = ""
            disabled["\(driver).required"] = "false"
        }
        return disabled
    }

    private func runChecked(
        repoPath: String,
        args: [String],
        stdinData: Data? = nil,
        hasPromisor: Bool,
        maxStdoutBytes: Int? = nil,
        configuration: [String: String] = [:],
        acceptedExitCodes: Set<Int32> = [0]
    ) async throws -> GitExecutionResult {
        let result = try await runner.run(
            repoPath: repoPath,
            args: args,
            stdinData: stdinData,
            maxStdoutBytes: maxStdoutBytes,
            configuration: configuration
        )
        if !result.stdoutLimitExceeded, !acceptedExitCodes.contains(result.exitCode) {
            let err = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if hasPromisor || isMissingObjectError(err) {
                if isMissingObjectError(err) || err.lowercased().contains("promisor") || err.lowercased().contains("lazy") {
                    throw RepositoryOpenError.unsupportedPartialClone(
                        details: err.isEmpty ? "Offline partial clone cannot fetch missing objects." : err
                    )
                }
            }
            if err.lowercased().contains("permission denied") {
                throw RepositoryOpenError.permissionDenied(path: repoPath)
            }
            throw RepositoryOpenError.corruptedRepository(
                details: err.isEmpty ? "Git command failed with exit code \(result.exitCode)" : err
            )
        }
        return result
    }

    private func isMissingObjectError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("unable to read")
            || lower.contains("missing")
            || lower.contains("promisor")
            || lower.contains("lazy")
            || lower.contains("bad object")
            || lower.contains("invalid object")
            || lower.contains("could not read")
    }
}

// MARK: - Review Workspace

extension CLIGitReader: GitReviewing {
    public static let historyLimit = 500
    private static let reviewOutputLimit = 16 * 1024 * 1024
    private static let reviewDiffOptions = ["-M", "--no-ext-diff", "--no-textconv", "--no-color", "--no-relative"]
    private static let patchOptions = reviewDiffOptions + ["--patch", "--submodule=short", "--src-prefix=a/", "--dst-prefix=b/"]

    public func patch(for target: PatchTarget, in repository: RepositoryIdentity) async throws -> FilePatch {
        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)
        do {
            switch target {
            case .commit(let commit, let file):
                let paths = try Self.reviewPaths(file.path, original: file.previousPath)
                let oid = try Self.validateReviewOID(commit.oid)
                if commit.isShallowBoundary {
                    return FilePatch(status: .unavailable(reason: "The parent commit is missing from this shallow clone."))
                }
                if file.isBinary { return FilePatch(status: .binary) }
                let args: [String]
                if let parent = commit.parentOIDs.first {
                    args = ["diff"] + Self.patchOptions + [try Self.validateReviewOID(parent), oid]
                } else {
                    args = ["diff-tree", "--no-commit-id", "-r", "--root"] + Self.patchOptions + [oid]
                }
                return try await readFilePatch(
                    args: ["--literal-pathspecs"] + args + ["--"] + paths,
                    in: repository,
                    hasPromisor: hasPromisor
                )
            case .staged(let entry):
                let paths = try Self.reviewPaths(entry.path, original: entry.originalPath)
                if entry.isConflicted { return Self.conflictedPatch }
                if !entry.isStaged { return FilePatch(status: .empty) }
                return try await readFilePatch(
                    args: ["--literal-pathspecs", "diff", "--cached", "--ignore-submodules=dirty"] + Self.patchOptions + ["--"] + paths,
                    in: repository,
                    hasPromisor: hasPromisor
                )
            case .unstaged(let entry):
                let paths = try Self.reviewPaths(entry.path, original: entry.originalPath)
                if entry.isConflicted { return Self.conflictedPatch }
                if entry.isUntracked {
                    return try await untrackedPatch(at: entry.path, in: repository, hasPromisor: hasPromisor)
                }
                if !entry.isUnstaged { return FilePatch(status: .empty) }
                let configuration = try await workingTreeConfiguration(in: repository)
                return try await readFilePatch(
                    args: ["--literal-pathspecs", "diff", "--ignore-submodules=dirty"] + Self.patchOptions + ["--"] + paths,
                    in: repository,
                    hasPromisor: hasPromisor,
                    configuration: configuration
                )
            }
        } catch RepositoryOpenError.unsupportedPartialClone {
            return FilePatch(status: .unavailable(reason: "Required Git objects are unavailable locally."))
        }
    }

    public func history(
        for target: HistoryTarget,
        in repository: RepositoryIdentity,
        period: ReportingPeriod?
    ) async throws -> [CommitRecord] {
        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)
        async let shallowResult = readShallowBoundaryParents(in: repository)

        switch target {
        case .file(let file), .fileAtCommit(let file, _):
            _ = try Self.reviewPaths(file)
            let oid: String
            if case .fileAtCommit(_, let anchor) = target {
                oid = try await verifyReviewOID(anchor, in: repository)
            } else {
                let head = try await readHeadState(in: repository, hasPromisor: hasPromisor)
                guard let headOID = head.currentOID else { return [] }
                oid = headOID
            }
            let shallowParents = try await shallowResult
            let log = ["--literal-pathspecs", "log", "--follow", "-M", "--topo-order"]
            if let period {
                return try await readFileHistory(
                    args: log + Self.reviewLogDisplayOptions + ["--format=%H%x00%ct", oid, "--", file],
                    period: period,
                    in: repository,
                    hasPromisor: hasPromisor,
                    shallowParents: shallowParents
                )
            }
            return try await readReviewLog(
                args: log + Self.reviewLogOptions + [oid, "--", file],
                in: repository,
                hasPromisor: hasPromisor,
                shallowParents: shallowParents
            )
        case .folder, .folderActivityRoot:
            var dateArgs: [String] = []
            if let period {
                let start = max(0, Int(period.startInstant.timeIntervalSince1970))
                let end = Int(period.endExclusiveInstant.timeIntervalSince1970) - 1
                guard end >= start else { return [] }
                dateArgs = ["--since-as-filter=@\(start)", "--until=@\(end)"]
            }
            let pathspecs: [String]
            if case .folder(let folder) = target, !folder.isEmpty {
                _ = try Self.reviewPaths(folder)
                pathspecs = [":(top,literal)\(folder)/"]
            } else if case .folderActivityRoot = target {
                pathspecs = [":(top,glob)*", ":(top,literal)Root files/"]
            } else {
                pathspecs = [":(top,glob)*"]
            }
            async let refsResult = readAllRefs(in: repository, hasPromisor: hasPromisor)
            async let headResult = readHeadState(in: repository, hasPromisor: hasPromisor)
            let (refs, head, shallowParents) = try await (refsResult, headResult, shallowResult)
            var tips = Set(refs.filter { $0.kind == .localBranch }.map(\.targetOID))
            if let oid = head.currentOID { tips.insert(oid) }
            guard !tips.isEmpty else { return [] }
            let stdin = Data((tips.sorted().joined(separator: "\n") + "\n").utf8)
            return try await readReviewLog(
                args: ["log", "--topo-order", "--full-history", "--no-merges", "--stdin"] + Self.reviewLogOptions + dateArgs + ["--"] + pathspecs,
                in: repository,
                stdinData: stdin,
                hasPromisor: hasPromisor,
                shallowParents: shallowParents
            )
        }
    }

    public func compare(_ base: ReviewRef, to head: ReviewRef, in repository: RepositoryIdentity) async throws -> RefComparison {
        let hasPromisor = try await hasPromisorConfiguration(in: repository.workingTreePath)
        async let baseResult = verifyReviewOID(base.oid, in: repository)
        async let headResult = verifyReviewOID(head.oid, in: repository)
        async let shallowResult = readShallowBoundaryParents(in: repository)
        let (baseOID, headOID, shallowParents) = try await (baseResult, headResult, shallowResult)
        let isShallow = FileManager.default.fileExists(atPath: repository.commonGitDirPath + "/shallow")
        let normalizedBase = ReviewRef(name: base.name, oid: baseOID)
        let normalizedHead = ReviewRef(name: head.name, oid: headOID)
        guard baseOID != headOID else {
            return RefComparison(base: normalizedBase, head: normalizedHead, baseOnly: [], headOnly: [], files: [], isShallow: isShallow)
        }

        async let countsResult = runChecked(
            repoPath: repository.workingTreePath,
            args: ["rev-list", "--left-right", "--count", "\(baseOID)...\(headOID)", "--"],
            hasPromisor: hasPromisor
        )
        async let baseCommits = readReviewLog(
            args: ["log", "--topo-order"] + Self.reviewLogOptions + [baseOID, "^\(headOID)", "--"],
            in: repository,
            hasPromisor: hasPromisor,
            shallowParents: shallowParents
        )
        async let headCommits = readReviewLog(
            args: ["log", "--topo-order"] + Self.reviewLogOptions + [headOID, "^\(baseOID)", "--"],
            in: repository,
            hasPromisor: hasPromisor,
            shallowParents: shallowParents
        )
        async let files = compareReviewFiles(baseOID, headOID, in: repository, hasPromisor: hasPromisor)

        let counts = try await countsResult.stdoutString.split(whereSeparator: \.isWhitespace)
        guard counts.count == 2, let baseCount = Int(counts[0]), let headCount = Int(counts[1]) else {
            throw RepositoryOpenError.corruptedRepository(details: "Unexpected local commit comparison counts.")
        }
        return try await RefComparison(
            base: normalizedBase,
            head: normalizedHead,
            baseOnly: baseCommits,
            headOnly: headCommits,
            files: files,
            baseOnlyCount: baseCount,
            headOnlyCount: headCount,
            isShallow: isShallow
        )
    }

    private static let reviewLogDisplayOptions = [
        "-z", "--no-decorate", "--no-notes", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--no-mailmap"
    ]
    private static let reviewLogOptions = reviewLogDisplayOptions + ["--max-count=\(historyLimit)", GitOutputParsers.commitLogFormat]

    private static var conflictedPatch: FilePatch {
        FilePatch(status: .unavailable(reason: "This path has an unresolved merge conflict."))
    }

    private static func reviewPaths(_ path: String, original: String? = nil) throws -> [String] {
        let paths = original.map { [$0, path] } ?? [path]
        for candidate in paths {
            let components = candidate.split(separator: "/", omittingEmptySubsequences: false)
            guard !candidate.utf8.contains(0),
                  !components.isEmpty,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }) else {
                throw GitReviewError.invalidPath
            }
        }
        return paths
    }

    private static func validateReviewOID(_ oid: String) throws -> String {
        let bytes = oid.utf8
        guard bytes.count == 40 || bytes.count == 64,
              bytes.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw GitReviewError.invalidObjectID
        }
        return oid.lowercased()
    }

    private func verifyReviewOID(_ rawOID: String, in repository: RepositoryIdentity) async throws -> String {
        let oid = try Self.validateReviewOID(rawOID)
        let result = try await runner.run(
            repoPath: repository.workingTreePath,
            args: ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(oid)^{commit}"]
        )
        guard result.exitCode == 0 else { throw GitReviewError.invalidObjectID }
        let objectID = try Self.validateReviewOID(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
        guard objectID.utf8.count == oid.utf8.count else { throw GitReviewError.invalidObjectID }
        return objectID
    }

    private func readFilePatch(
        args: [String],
        in repository: RepositoryIdentity,
        hasPromisor: Bool,
        configuration: [String: String] = [:],
        acceptedExitCodes: Set<Int32> = [0]
    ) async throws -> FilePatch {
        let result = try await runChecked(
            repoPath: repository.workingTreePath,
            args: args,
            hasPromisor: hasPromisor,
            maxStdoutBytes: FilePatch.byteLimit,
            configuration: configuration,
            acceptedExitCodes: acceptedExitCodes
        )
        if result.stdoutLimitExceeded { return FilePatch(status: .tooLarge(limitBytes: FilePatch.byteLimit)) }
        if result.stdout.isEmpty {
            return result.exitCode == 0 ? FilePatch(status: .empty) : FilePatch(status: .unavailable(reason: "The file is unavailable in the working tree."))
        }
        let text = result.stdoutString
        if text.split(separator: "\n").contains(where: { $0.hasPrefix("Binary files ") && $0.hasSuffix(" differ") }) {
            return FilePatch(status: .binary)
        }
        return FilePatch(text: text)
    }

    private func untrackedPatch(at path: String, in repository: RepositoryIdentity, hasPromisor: Bool) async throws -> FilePatch {
        let root = URL(fileURLWithPath: repository.workingTreePath).resolvingSymlinksInPath()
        let file = root.appendingPathComponent(path, isDirectory: false)
        let parent = file.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath() == parent,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular || type == .typeSymbolicLink else {
            return FilePatch(status: .unavailable(reason: "The file is unavailable in the working tree."))
        }
        let untracked = try await runChecked(
            repoPath: repository.workingTreePath,
            args: ["--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "-z", "--", path],
            hasPromisor: hasPromisor,
            maxStdoutBytes: path.utf8.count + 1
        )
        guard !untracked.stdoutLimitExceeded, untracked.stdout == Data((path + "\0").utf8) else {
            return FilePatch(status: .unavailable(reason: "The file is no longer listed as untracked."))
        }
        let configuration = try await workingTreeConfiguration(in: repository)
        return try await readFilePatch(
            args: ["diff", "--no-index"] + Self.patchOptions + ["--", "/dev/null", "./\(path)"],
            in: repository,
            hasPromisor: hasPromisor,
            configuration: configuration,
            acceptedExitCodes: [0, 1]
        )
    }

    private func readFileHistory(
        args: [String],
        period: ReportingPeriod,
        in repository: RepositoryIdentity,
        hasPromisor: Bool,
        shallowParents: [String: Set<String>]
    ) async throws -> [CommitRecord] {
        // Git must see renames outside the date range before we can select matching commits.
        let result = try await runChecked(
            repoPath: repository.workingTreePath,
            args: args,
            hasPromisor: hasPromisor,
            maxStdoutBytes: Self.reviewOutputLimit
        )
        guard !result.stdoutLimitExceeded else { throw GitReviewError.outputTooLarge(operation: "File history") }
        let fields = result.stdout.split(separator: 0)
        var oids: [String] = []
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            guard let timestamp = TimeInterval(String(decoding: fields[index + 1], as: UTF8.self)),
                  period.containsCommitterDate(Date(timeIntervalSince1970: timestamp)) else { continue }
            oids.append(String(decoding: fields[index], as: UTF8.self))
            if oids.count == Self.historyLimit { break }
        }
        guard !oids.isEmpty else { return [] }
        let stdin = Data((oids.joined(separator: "\n") + "\n").utf8)
        return try await readReviewLog(
            args: ["log", "--no-walk=unsorted", "--stdin"] + Self.reviewLogOptions,
            in: repository,
            stdinData: stdin,
            hasPromisor: hasPromisor,
            shallowParents: shallowParents
        )
    }

    private func readReviewLog(
        args: [String],
        in repository: RepositoryIdentity,
        stdinData: Data? = nil,
        hasPromisor: Bool,
        shallowParents: [String: Set<String>]
    ) async throws -> [CommitRecord] {
        let result = try await runChecked(
            repoPath: repository.workingTreePath,
            args: args,
            stdinData: stdinData,
            hasPromisor: hasPromisor,
            maxStdoutBytes: Self.reviewOutputLimit
        )
        guard !result.stdoutLimitExceeded else { throw GitReviewError.outputTooLarge(operation: "Commit history") }
        return GitOutputParsers.parseCommitLog(result.stdout, shallowParentsByOID: shallowParents)
    }

    private func compareReviewFiles(
        _ baseOID: String,
        _ headOID: String,
        in repository: RepositoryIdentity,
        hasPromisor: Bool
    ) async throws -> [ChangedFileStat] {
        let args = ["diff"] + Self.reviewDiffOptions + ["--submodule=short", "-z"]
        let revisions = [baseOID, headOID, "--"]
        async let numstatResult = runChecked(
            repoPath: repository.workingTreePath,
            args: args + ["--numstat"] + revisions,
            hasPromisor: hasPromisor,
            maxStdoutBytes: Self.reviewOutputLimit
        )
        async let nameStatusResult = runChecked(
            repoPath: repository.workingTreePath,
            args: args + ["--name-status"] + revisions,
            hasPromisor: hasPromisor,
            maxStdoutBytes: Self.reviewOutputLimit
        )
        let (numstat, names) = try await (numstatResult, nameStatusResult)
        guard !numstat.stdoutLimitExceeded, !names.stdoutLimitExceeded else {
            throw GitReviewError.outputTooLarge(operation: "Changed file listing")
        }
        return GitOutputParsers.mergeNumstat(
            GitOutputParsers.parseNumstatZ(numstat.stdout),
            withNameStatus: GitOutputParsers.parseNameStatusZ(names.stdout)
        )
    }
}
