import Foundation

/// Thread-safe cache of immutable per-commit diff statistics keyed by
/// `(commonGitDirPath, oid, comparisonPolicy)`.
public actor CommitStatsCache {
    public struct CacheKey: Hashable, Sendable {
        public let commonGitDirPath: String
        public let oid: String
        public let comparisonPolicy: String

        public init(
            commonGitDirPath: String,
            oid: String,
            comparisonPolicy: String = "default"
        ) {
            self.commonGitDirPath = commonGitDirPath
            self.oid = oid
            self.comparisonPolicy = comparisonPolicy
        }
    }

    private var numstatsByCommit: [CacheKey: [ChangedFileStat]] = [:]
    private var fullDiffsByCommit: [CacheKey: CommitDiffSummary] = [:]

    public init() {}

    public func cachedNumstats(
        for oids: [String],
        commonGitDirPath: String,
        comparisonPolicy: String = "non-merge-root"
    ) -> (hits: [String: [ChangedFileStat]], misses: [String]) {
        var hits: [String: [ChangedFileStat]] = [:]
        var misses: [String] = []
        for oid in oids {
            let key = CacheKey(
                commonGitDirPath: commonGitDirPath,
                oid: oid,
                comparisonPolicy: comparisonPolicy
            )
            if let stats = numstatsByCommit[key] {
                hits[oid] = stats
            } else {
                misses.append(oid)
            }
        }
        return (hits, misses)
    }

    public func storeNumstats(
        _ statsByOID: [String: [ChangedFileStat]],
        commonGitDirPath: String,
        comparisonPolicy: String = "non-merge-root"
    ) {
        for (oid, stats) in statsByOID {
            let key = CacheKey(
                commonGitDirPath: commonGitDirPath,
                oid: oid,
                comparisonPolicy: comparisonPolicy
            )
            numstatsByCommit[key] = stats
        }
    }

    public func cachedDiffSummary(
        for oid: String,
        commonGitDirPath: String,
        comparisonPolicy: String
    ) -> CommitDiffSummary? {
        fullDiffsByCommit[CacheKey(
            commonGitDirPath: commonGitDirPath,
            oid: oid,
            comparisonPolicy: comparisonPolicy
        )]
    }

    public func storeDiffSummary(
        _ summary: CommitDiffSummary,
        commonGitDirPath: String,
        comparisonPolicy: String
    ) {
        let key = CacheKey(
            commonGitDirPath: commonGitDirPath,
            oid: summary.commitOID,
            comparisonPolicy: comparisonPolicy
        )
        fullDiffsByCommit[key] = summary
    }

    public func clear() {
        numstatsByCommit.removeAll()
        fullDiffsByCommit.removeAll()
    }
}
