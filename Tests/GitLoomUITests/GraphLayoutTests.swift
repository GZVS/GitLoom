import XCTest
@testable import GitLoomCore

final class GraphLayoutTests: XCTestCase {
    private let engine = GraphLayoutEngine()

    private func makeCommit(
        oid: String,
        parents: [String] = [],
        unavailableShallowParents: Set<String> = [],
        isShallowBoundary: Bool = false,
        subject: String = "Commit",
        author: String = "Alice",
        refBadges: [RefBadge] = [],
        offsetMinutes: Int = 0
    ) -> CommitRecord {
        let date = Date(timeIntervalSince1970: 1_764_000_000 + Double(offsetMinutes * 60))
        return CommitRecord(
            oid: oid,
            parentOIDs: parents,
            unavailableShallowParentOIDs: unavailableShallowParents,
            isShallowBoundary: isShallowBoundary,
            subject: subject,
            authorName: author,
            authorEmail: "\(author.lowercased())@example.com",
            authorDate: date,
            committerName: author,
            committerEmail: "\(author.lowercased())@example.com",
            committerDate: date,
            refBadges: refBadges
        )
    }

    func testEmptyCommitsReturnsSingleLaneEmptyPage() {
        let page = engine.layout(commits: [], head: .unborn(branchName: "main"), pageIndex: 0, pageSize: 100)
        XCTAssertTrue(page.nodes.isEmpty)
        XCTAssertEqual(page.maxLaneCount, 1)
        XCTAssertEqual(page.totalCommits, 0)
        XCTAssertFalse(page.hasMorePages)
    }

    func testLinearHistoryAssignsLaneZeroMintSolidHeadHexagonAndCircles() {
        let c3 = makeCommit(oid: "3333333aaa", parents: ["2222222bbb"], subject: "Top commit", offsetMinutes: 30)
        let c2 = makeCommit(oid: "2222222bbb", parents: ["1111111ccc"], subject: "Middle commit", offsetMinutes: 20)
        let c1 = makeCommit(oid: "1111111ccc", parents: [], subject: "Initial commit", offsetMinutes: 10)

        let page = engine.layout(
            commits: [c3, c2, c1],
            head: .attached(branchName: "main", oid: c3.oid),
            pageIndex: 0,
            pageSize: 100
        )

        XCTAssertEqual(page.nodes.count, 3)
        XCTAssertEqual(page.maxLaneCount, 1)
        XCTAssertFalse(page.hasMorePages)

        XCTAssertEqual(page.nodes[0].laneIndex, 0)
        XCTAssertEqual(page.nodes[0].paletteRole, .mint)
        XCTAssertEqual(page.nodes[0].strokeStyle, .solid)
        XCTAssertTrue(page.nodes[0].isHead)
        XCTAssertEqual(page.nodes[0].glyphShape, .hexagon)
        XCTAssertEqual(page.nodes[0].outgoingEdges.count, 1)
        XCTAssertEqual(page.nodes[0].outgoingEdges[0].toLane, 0)
        XCTAssertNil(page.nodes[0].outgoingEdges[0].continuation)

        XCTAssertEqual(page.nodes[1].glyphShape, .circle)
        XCTAssertFalse(page.nodes[1].isHead)
        XCTAssertEqual(page.nodes[2].glyphShape, .circle)
        XCTAssertTrue(page.nodes[2].outgoingEdges.isEmpty)
    }

    func testForkMergeSharedAncestorsAndLaneReuse() {
        // Topology (newest-first):
        // headCommit (HEAD) -> mergeCommit
        // mergeCommit (merge of mainMid + featTip)
        // featTip -> baseCommit (shared ancestor)
        // mainMid -> baseCommit (shared ancestor)
        // baseCommit -> []
        let baseCommit = makeCommit(oid: "base0000", parents: [], subject: "Base commit", offsetMinutes: 10)
        let mainMid = makeCommit(oid: "main0001", parents: [baseCommit.oid], subject: "Main work", offsetMinutes: 20)
        let featTip = makeCommit(oid: "feat0001", parents: [baseCommit.oid], subject: "Feature work", offsetMinutes: 25)
        let mergeCommit = makeCommit(
            oid: "merg0001",
            parents: [mainMid.oid, featTip.oid],
            subject: "Merge feature into main",
            offsetMinutes: 30
        )
        let headCommit = makeCommit(
            oid: "head0001",
            parents: [mergeCommit.oid],
            subject: "Post-merge commit",
            offsetMinutes: 40
        )

        let page = engine.layout(
            commits: [headCommit, mergeCommit, featTip, mainMid, baseCommit],
            head: .attached(branchName: "main", oid: headCommit.oid),
            pageIndex: 0,
            pageSize: 100
        )

        XCTAssertEqual(page.nodes.count, 5)
        XCTAssertEqual(page.maxLaneCount, 2)

        // Row 0: headCommit at lane 0 (.hexagon)
        XCTAssertEqual(page.nodes[0].laneIndex, 0)
        XCTAssertEqual(page.nodes[0].glyphShape, .hexagon)

        // Row 1: non-HEAD mergeCommit at lane 0 (.diamond), primary -> lane 0, secondary -> lane 1 (.amber, .dashed)
        let mergeNode = page.nodes[1]
        XCTAssertEqual(mergeNode.laneIndex, 0)
        XCTAssertEqual(mergeNode.glyphShape, .diamond)
        XCTAssertEqual(mergeNode.outgoingEdges.count, 2)
        XCTAssertEqual(mergeNode.outgoingEdges[0].toLane, 0)
        XCTAssertFalse(mergeNode.outgoingEdges[0].isMergeSecondaryEdge)
        XCTAssertEqual(mergeNode.outgoingEdges[1].toLane, 1)
        XCTAssertTrue(mergeNode.outgoingEdges[1].isMergeSecondaryEdge)
        XCTAssertEqual(mergeNode.outgoingEdges[1].paletteRole, .amber)
        XCTAssertEqual(mergeNode.outgoingEdges[1].strokeStyle, .dashed)

        // Row 2: featTip on lane 1 (.amber, .dashed), while lane 0 passes straight through for mainMid
        let featNode = page.nodes[2]
        XCTAssertEqual(featNode.laneIndex, 1)
        XCTAssertEqual(featNode.paletteRole, .amber)
        XCTAssertEqual(featNode.strokeStyle, .dashed)
        XCTAssertEqual(featNode.activePassthroughLanes.map(\.laneIndex), [0])
        XCTAssertEqual(featNode.outgoingEdges.first?.toLane, 1)

        // Row 3: mainMid on lane 0, lane 1 passes through expecting baseCommit; mainMid converges to lane 1 (or lane 0)
        let mainNode = page.nodes[3]
        XCTAssertEqual(mainNode.laneIndex, 0)
        XCTAssertEqual(mainNode.activePassthroughLanes.map(\.laneIndex), [1])
        // Since lane 1 already expects baseCommit, mainMid connects directly to lane 1 and frees lane 0
        XCTAssertEqual(mainNode.outgoingEdges.first?.toLane, 1)

        // Row 4: baseCommit lands on lane 1 with no dangling passthrough lanes
        let baseNode = page.nodes[4]
        XCTAssertEqual(baseNode.commit.oid, baseCommit.oid)
        XCTAssertEqual(baseNode.laneIndex, 1)
        XCTAssertTrue(baseNode.activePassthroughLanes.isEmpty)
    }

    func testPaginationPeriodBoundaryAndShallowBoundaryContinuations() {
        let missingPeriodOID = "aaaa11110000"
        let missingShallowOID = "bbbb22220000"

        let c3 = makeCommit(oid: "cccc3333", parents: ["cccc2222"], subject: "Top of page", offsetMinutes: 30)
        let c2 = makeCommit(oid: "cccc2222", parents: ["cccc1111"], subject: "Page boundary commit", offsetMinutes: 20)
        let c1 = makeCommit(
            oid: "cccc1111",
            parents: [missingPeriodOID, missingShallowOID],
            unavailableShallowParents: [missingShallowOID],
            isShallowBoundary: true,
            subject: "Shallow merge boundary",
            offsetMinutes: 10
        )
        // Add an unrelated commit after c1 to verify missing parents do NOT leak zombie passthrough lanes
        let c0 = makeCommit(oid: "cccc0000", parents: [], subject: "Unrelated branch root", offsetMinutes: 5)

        // Page 0 of size 2 -> c2's parent c1 is in commits but on page 1
        let page0 = engine.layout(
            commits: [c3, c2, c1, c0],
            head: .attached(branchName: "main", oid: c3.oid),
            pageIndex: 0,
            pageSize: 2
        )
        XCTAssertEqual(page0.nodes.count, 2)
        XCTAssertTrue(page0.hasMorePages)
        XCTAssertEqual(page0.nodes[1].outgoingEdges.first?.continuation, .parentOnNextPage(parentOID: c1.oid))

        // Full page -> c1 shows roundedSquare glyph and both boundary continuations
        let fullPage = engine.layout(
            commits: [c3, c2, c1, c0],
            head: .attached(branchName: "main", oid: c3.oid),
            pageIndex: 0,
            pageSize: 10
        )
        XCTAssertFalse(fullPage.hasMorePages)
        let shallowNode = fullPage.nodes[2]
        XCTAssertEqual(shallowNode.glyphShape, .roundedSquare)
        XCTAssertEqual(shallowNode.outgoingEdges.count, 2)
        XCTAssertEqual(
            shallowNode.outgoingEdges[0].continuation,
            .parentOutsidePeriod(parentOID: missingPeriodOID)
        )
        XCTAssertEqual(
            shallowNode.outgoingEdges[1].continuation,
            .unavailableShallowParent(parentOID: missingShallowOID)
        )

        // c0 after c1 should have NO zombie passthrough lanes from missing parents
        XCTAssertTrue(fullPage.nodes[3].activePassthroughLanes.isEmpty)
    }

    func testDeterministicLayoutAndAccessibilitySummaryContents() {
        let badge = RefBadge(
            name: "main",
            fullRefName: "refs/heads/main",
            targetOID: "deadbeef1234",
            kind: .localBranch,
            isCurrentHead: true
        )
        let commit = makeCommit(
            oid: "deadbeef1234",
            parents: ["000011112222"],
            unavailableShallowParents: ["000011112222"],
            isShallowBoundary: true,
            subject: "Restore the last open notebook.",
            author: "Bob",
            refBadges: [badge]
        )

        let first = engine.layout(commits: [commit], head: .attached(branchName: "main", oid: commit.oid), pageIndex: 0, pageSize: 100)
        let second = engine.layout(commits: [commit], head: .attached(branchName: "main", oid: commit.oid), pageIndex: 0, pageSize: 100)

        XCTAssertEqual(first, second)
        let summary = first.nodes[0].accessibilitySummary
        XCTAssertTrue(summary.contains("HEAD"))
        XCTAssertTrue(summary.contains("deadbee"))
        XCTAssertTrue(summary.contains("Restore the last open notebook."))
        XCTAssertTrue(summary.contains("Bob"))
        XCTAssertTrue(summary.contains("main"))
        XCTAssertTrue(summary.contains("lane 1"))
        XCTAssertTrue(summary.contains("Shallow history boundary"))
    }

    func testThreeConcurrentLanesUseMintAmberLilacAndDistinctStrokes() {
        // Root commit shared by 3 branches merged at top:
        // m1 merges (b0, b1), b1 merges (b1a, b2) -> 3 simultaneous lanes
        let root = makeCommit(oid: "root0000", parents: [], subject: "Root", offsetMinutes: 1)
        let b2 = makeCommit(oid: "branch20", parents: [root.oid], subject: "Branch 2", offsetMinutes: 10)
        let b1 = makeCommit(oid: "branch10", parents: [root.oid], subject: "Branch 1", offsetMinutes: 20)
        let b0 = makeCommit(oid: "branch00", parents: [root.oid], subject: "Branch 0", offsetMinutes: 30)
        let octopus = makeCommit(
            oid: "octo0000",
            parents: [b0.oid, b1.oid, b2.oid],
            subject: "Octopus merge",
            offsetMinutes: 40
        )

        let page = engine.layout(
            commits: [octopus, b0, b1, b2, root],
            head: .attached(branchName: "main", oid: octopus.oid),
            pageIndex: 0,
            pageSize: 100
        )

        XCTAssertEqual(page.maxLaneCount, 3)
        XCTAssertEqual(page.nodes[1].laneIndex, 0)
        XCTAssertEqual(page.nodes[1].paletteRole, .mint)
        XCTAssertEqual(page.nodes[1].strokeStyle, .solid)

        XCTAssertEqual(page.nodes[2].laneIndex, 1)
        XCTAssertEqual(page.nodes[2].paletteRole, .amber)
        XCTAssertEqual(page.nodes[2].strokeStyle, .dashed)

        XCTAssertEqual(page.nodes[3].laneIndex, 2)
        XCTAssertEqual(page.nodes[3].paletteRole, .lilac)
        XCTAssertEqual(page.nodes[3].strokeStyle, .dashDot)
    }
}
