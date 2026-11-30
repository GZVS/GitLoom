import Foundation
import GitLoomCore

/// Disposable real-Git recreation of the `atlas-notes` reference fixture from `GitLoom-Build-Guide.md`.
public final class AtlasNotesFixture {
    public let rootURL: URL
    public let repositoryURL: URL
    public let remoteURL: URL
    public let period: ReportingPeriod

    public let c1RootOID: String
    public let c2MainOID: String
    public let c3TagFilterOID: String
    public let c4TagFilterTipOID: String
    public let merge1OID: String
    public let c5QuickCaptureOID: String
    public let c6QuickCaptureTipOID: String
    public let merge2OID: String
    public let headCommitOID: String

    private init(
        rootURL: URL,
        repositoryURL: URL,
        remoteURL: URL,
        period: ReportingPeriod,
        c1RootOID: String,
        c2MainOID: String,
        c3TagFilterOID: String,
        c4TagFilterTipOID: String,
        merge1OID: String,
        c5QuickCaptureOID: String,
        c6QuickCaptureTipOID: String,
        merge2OID: String,
        headCommitOID: String
    ) {
        self.rootURL = rootURL
        self.repositoryURL = repositoryURL
        self.remoteURL = remoteURL
        self.period = period
        self.c1RootOID = c1RootOID
        self.c2MainOID = c2MainOID
        self.c3TagFilterOID = c3TagFilterOID
        self.c4TagFilterTipOID = c4TagFilterTipOID
        self.merge1OID = merge1OID
        self.c5QuickCaptureOID = c5QuickCaptureOID
        self.c6QuickCaptureTipOID = c6QuickCaptureTipOID
        self.merge2OID = merge2OID
        self.headCommitOID = headCommitOID
    }

    public static func create() throws -> AtlasNotesFixture {
        let rootURL = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-atlas-notes-")
        let remoteURL = rootURL.appendingPathComponent("origin.git", isDirectory: true)
        let repoURL = rootURL.appendingPathComponent("atlas-notes", isDirectory: true)

        try FileManager.default.createDirectory(at: remoteURL, withIntermediateDirectories: true)
        try GitFixtureBuilder.runGit(in: remoteURL, args: ["init", "--bare", "-b", "main"])
        try GitFixtureBuilder.initRepository(at: repoURL, initialBranch: "main")

        // C1 (main root): Core +65/-0, Docs +16/-0
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Core/NotebookModel.swift",
            lineCount: 45,
            seed: "c1-model"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Core/NotebookStore.swift",
            lineCount: 20,
            seed: "c1-store"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Docs/Architecture.md",
            lineCount: 16,
            seed: "c1-arch"
        )
        let c1 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Initialize Atlas Notes workspace model",
            isoDate: "2026-11-23T10:00:00Z",
            authorName: "Maya Lin",
            authorEmail: "maya@atlasnotes.dev"
        )

        // C2 (main): Core +0/-5, App +25/-0
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Core/NotebookStore.swift",
            additions: 0,
            deletions: 5,
            tag: "c2-store"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "App/MainWindow.swift",
            lineCount: 25,
            seed: "c2-window"
        )
        let c2 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Add main notebook window shell",
            isoDate: "2026-11-24T10:00:00Z",
            authorName: "Alex Rivera",
            authorEmail: "alex@atlasnotes.dev"
        )

        // Branch feat/tag-filter from C2
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-b", "feat/tag-filter"])

        // C3 (feat/tag-filter): Core +15/-0
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Core/TagFilter.swift",
            lineCount: 15,
            seed: "c3-tag"
        )
        let c3 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Implement tag filtering query parser",
            isoDate: "2026-11-24T15:00:00Z",
            authorName: "Samira Patel",
            authorEmail: "samira@atlasnotes.dev"
        )

        // C4 (feat/tag-filter tip): Core +0/-10, Tests +22/-0
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Core/TagFilter.swift",
            additions: 0,
            deletions: 10,
            tag: "c4-tag"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Tests/TagFilterTests.swift",
            lineCount: 22,
            seed: "c4-tests"
        )
        let c4 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Simplify tag predicate and add unit tests",
            isoDate: "2026-11-25T11:00:00Z",
            authorName: "Samira Patel",
            authorEmail: "samira@atlasnotes.dev"
        )

        // M1 on main: merge feat/tag-filter (retaining feat/tag-filter branch ref)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "main"])
        let m1 = try GitFixtureBuilder.mergeNoFF(
            in: repoURL,
            branch: "feat/tag-filter",
            message: "Merge feat/tag-filter into main",
            isoDate: "2026-11-26T09:00:00Z",
            authorName: "Maya Lin",
            authorEmail: "maya@atlasnotes.dev"
        )

        // Branch feat/quick-capture from M1
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-b", "feat/quick-capture"])

        // C5 (feat/quick-capture): App +27/-0, Docs +8/-0, Tests +23/-0
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "App/QuickCapturePanel.swift",
            lineCount: 27,
            seed: "c5-qc-app"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Docs/QuickCapture.md",
            lineCount: 8,
            seed: "c5-qc-docs"
        )
        try GitFixtureBuilder.writeNewFile(
            in: repoURL,
            relativePath: "Tests/QuickCaptureTests.swift",
            lineCount: 23,
            seed: "c5-qc-tests"
        )
        let c5 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Add quick capture floating panel",
            isoDate: "2026-11-26T14:00:00Z",
            authorName: "Alex Rivera",
            authorEmail: "alex@atlasnotes.dev"
        )

        // C6 (feat/quick-capture tip): App +0/-13, Docs +0/-4, Tests +0/-8
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "App/QuickCapturePanel.swift",
            additions: 0,
            deletions: 13,
            tag: "c6-qc-app"
        )
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Docs/QuickCapture.md",
            additions: 0,
            deletions: 4,
            tag: "c6-qc-docs"
        )
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Tests/QuickCaptureTests.swift",
            additions: 0,
            deletions: 8,
            tag: "c6-qc-tests"
        )
        let c6 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Trim quick capture shortcuts before review",
            isoDate: "2026-11-27T16:00:00Z",
            authorName: "Alex Rivera",
            authorEmail: "alex@atlasnotes.dev"
        )

        // M2 on main: merge feat/quick-capture (retaining feat/quick-capture branch ref)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "main"])
        let m2 = try GitFixtureBuilder.mergeNoFF(
            in: repoURL,
            branch: "feat/quick-capture",
            message: "Merge feat/quick-capture into main",
            isoDate: "2026-11-28T10:00:00Z",
            authorName: "Maya Lin",
            authorEmail: "maya@atlasnotes.dev"
        )

        // C7 (main HEAD): "Restore the last open notebook", 3 files, +39/-8
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Core/NotebookStore.swift",
            additions: 20,
            deletions: 4,
            tag: "c7-store"
        )
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "App/MainWindow.swift",
            additions: 12,
            deletions: 3,
            tag: "c7-window"
        )
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Tests/TagFilterTests.swift",
            additions: 7,
            deletions: 1,
            tag: "c7-tests"
        )
        let c7 = try GitFixtureBuilder.commitAll(
            in: repoURL,
            message: "Restore the last open notebook",
            isoDate: "2026-11-29T14:00:00Z",
            authorName: "Maya Lin",
            authorEmail: "maya@atlasnotes.dev"
        )

        // Configure bare origin remote & sync main
        try GitFixtureBuilder.runGit(in: repoURL, args: ["remote", "add", "origin", remoteURL.path])
        try GitFixtureBuilder.runGit(in: repoURL, args: ["push", "-u", "origin", "main"])

        // Create working-tree edits: 2 modified files (+22 / -7)
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "App/MainWindow.swift",
            additions: 14,
            deletions: 4,
            tag: "wt-window"
        )
        try GitFixtureBuilder.modifyFileDeterministically(
            in: repoURL,
            relativePath: "Docs/Architecture.md",
            additions: 8,
            deletions: 3,
            tag: "wt-arch"
        )

        let period = ReportingPeriod(
            startYear: 2026,
            startMonth: 11,
            startDay: 23,
            endYear: 2026,
            endMonth: 11,
            endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            preset: .sevenDays
        )

        return AtlasNotesFixture(
            rootURL: rootURL,
            repositoryURL: repoURL,
            remoteURL: remoteURL,
            period: period,
            c1RootOID: c1,
            c2MainOID: c2,
            c3TagFilterOID: c3,
            c4TagFilterTipOID: c4,
            merge1OID: m1,
            c5QuickCaptureOID: c5,
            c6QuickCaptureTipOID: c6,
            merge2OID: m2,
            headCommitOID: c7
        )
    }

    /// Commits both pending working-tree files on `main`, producing 10 commits, clean tree, and 1 ahead.
    @discardableResult
    public func commitPendingFilesOnMain() throws -> String {
        try GitFixtureBuilder.commitAll(
            in: repositoryURL,
            message: "Persist window restore and architecture notes",
            isoDate: "2026-11-29T18:00:00Z",
            authorName: "Maya Lin",
            authorEmail: "maya@atlasnotes.dev"
        )
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
