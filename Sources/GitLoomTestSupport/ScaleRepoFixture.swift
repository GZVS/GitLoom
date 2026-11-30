import Foundation
import GitLoomCore

/// Fast `git fast-import` generator creating a 1,500-commit multi-branch repository with merges and 200 files across 8 folders.
public final class ScaleRepoFixture {
    public let rootURL: URL
    public let repositoryURL: URL
    public let period: ReportingPeriod
    public let commitCount: Int

    private init(
        rootURL: URL,
        repositoryURL: URL,
        period: ReportingPeriod,
        commitCount: Int
    ) {
        self.rootURL = rootURL
        self.repositoryURL = repositoryURL
        self.period = period
        self.commitCount = commitCount
    }

    public static func create(commitCount: Int = 1500) throws -> ScaleRepoFixture {
        let rootURL = try GitFixtureBuilder.makeTempDirectory(prefix: "gitloom-scale-")
        let repoURL = rootURL.appendingPathComponent("scale-repo", isDirectory: true)
        try GitFixtureBuilder.initRepository(at: repoURL, initialBranch: "main")

        let folders = ["Core", "App", "UI", "Git", "Report", "Models", "Services", "Tests"]
        let filesPerFolder = 25 // 8 * 25 = 200 files
        var allPaths: [String] = []
        allPaths.reserveCapacity(folders.count * filesPerFolder)
        for folder in folders {
            for idx in 0..<filesPerFolder {
                allPaths.append("\(folder)/Module\(idx).swift")
            }
        }

        // Base epoch: 2026-11-23T00:05:00Z (300s apart -> 1500 commits span ~5.2 days inside Nov 23-29 UTC)
        let baseTimestamp = 1_795_392_300

        var stream = String()
        stream.reserveCapacity(commitCount * 220)

        // Commit 1 initializes all 200 files on main.
        var mark = 1
        let rootMark = mark
        stream += "commit refs/heads/main\n"
        stream += "mark :\(rootMark)\n"
        stream += "author Scale Builder <scale@gitloom.local> \(baseTimestamp) +0000\n"
        stream += "committer Scale Builder <scale@gitloom.local> \(baseTimestamp) +0000\n"
        let rootMsg = "Initialize 200 files across 8 folders"
        stream += "data \(rootMsg.utf8.count)\n\(rootMsg)\n"
        for path in allPaths {
            let body = "// \(path) initial\nlet value = 0\n"
            stream += "M 100644 inline \(path)\n"
            stream += "data \(body.utf8.count)\n\(body)"
        }

        var mainMark = rootMark
        var sideBranchMarks: [String: Int] = [
            "refs/heads/feat/lane-a": rootMark,
            "refs/heads/feat/lane-b": rootMark,
            "refs/heads/feat/lane-c": rootMark
        ]
        let sideBranchNames = ["refs/heads/feat/lane-a", "refs/heads/feat/lane-b", "refs/heads/feat/lane-c"]

        for index in 2...commitCount {
            mark += 1
            let ts = baseTimestamp + (index * 300)

            if index % 50 == 0 {
                // Merge one of the side branches into main.
                let branchIdx = (index / 50) % sideBranchNames.count
                let sideRef = sideBranchNames[branchIdx]
                let sideTip = sideBranchMarks[sideRef] ?? mainMark
                let msg = "Merge \(sideRef.replacingOccurrences(of: "refs/heads/", with: "")) (#\(index))"
                stream += "commit refs/heads/main\n"
                stream += "mark :\(mark)\n"
                stream += "author Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "committer Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "data \(msg.utf8.count)\n\(msg)\n"
                stream += "from :\(mainMark)\n"
                if sideTip != mainMark {
                    stream += "merge :\(sideTip)\n"
                }
                mainMark = mark
            } else if index % 4 == 0 {
                // Commit on a side branch.
                let branchIdx = (index / 4) % sideBranchNames.count
                let sideRef = sideBranchNames[branchIdx]
                let parentMark = sideBranchMarks[sideRef] ?? mainMark
                let filePath = allPaths[(index * 7) % allPaths.count]
                let body = "// \(filePath) rev \(index)\nlet value = \(index)\nlet extra = \(index * 2)\n"
                let msg = "Update \(filePath) on feature lane (#\(index))"
                stream += "commit \(sideRef)\n"
                stream += "mark :\(mark)\n"
                stream += "author Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "committer Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "data \(msg.utf8.count)\n\(msg)\n"
                stream += "from :\(parentMark)\n"
                stream += "M 100644 inline \(filePath)\n"
                stream += "data \(body.utf8.count)\n\(body)"
                sideBranchMarks[sideRef] = mark
            } else {
                // Commit on main.
                let filePath = allPaths[index % allPaths.count]
                let body = "// \(filePath) rev \(index)\nlet value = \(index)\nlet delta = \(index + 1)\n"
                let msg = "Commit \(index) touching \(filePath)"
                stream += "commit refs/heads/main\n"
                stream += "mark :\(mark)\n"
                stream += "author Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "committer Scale Builder <scale@gitloom.local> \(ts) +0000\n"
                stream += "data \(msg.utf8.count)\n\(msg)\n"
                stream += "from :\(mainMark)\n"
                stream += "M 100644 inline \(filePath)\n"
                stream += "data \(body.utf8.count)\n\(body)"
                mainMark = mark
            }
        }

        // Add annotated tag.
        let tagMsg = "Release milestone tag"
        stream += "tag v1.0.0\nfrom :\(mainMark)\ntagger Scale Builder <scale@gitloom.local> \(baseTimestamp + commitCount * 300) +0000\ndata \(tagMsg.utf8.count)\n\(tagMsg)\n"

        let streamData = Data(stream.utf8)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["fast-import", "--quiet"], stdinData: streamData)
        try GitFixtureBuilder.runGit(in: repoURL, args: ["checkout", "-f", "main"])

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

        return ScaleRepoFixture(
            rootURL: rootURL,
            repositoryURL: repoURL,
            period: period,
            commitCount: commitCount
        )
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
