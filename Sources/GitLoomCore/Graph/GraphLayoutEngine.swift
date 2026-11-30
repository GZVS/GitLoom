import Foundation

/// Deterministic, process-free branch graph layout engine.
///
/// Allocates commit lanes top-to-bottom (newest-first), preserves lane identity across
/// pages, emits explicit boundary continuations for missing/paginated parents, and assigns
/// accessible non-color shapes and stroke patterns alongside palette roles.
public struct GraphLayoutEngine: GraphLayoutComputing, Sendable {
    public init() {}

    public func layout(
        commits: [CommitRecord],
        head: HeadState,
        pageIndex: Int = 0,
        pageSize: Int = 100
    ) -> GraphLayoutPage {
        let safePageIndex = max(0, pageIndex)
        let safePageSize = max(1, pageSize)

        guard !commits.isEmpty else {
            return GraphLayoutPage(
                nodes: [],
                maxLaneCount: 1,
                pageIndex: safePageIndex,
                pageSize: safePageSize,
                totalCommits: 0,
                hasMorePages: false
            )
        }

        let startIndex = safePageIndex * safePageSize
        let endIndex = min(commits.count, startIndex + safePageSize)

        guard startIndex < endIndex else {
            return GraphLayoutPage(
                nodes: [],
                maxLaneCount: 1,
                pageIndex: safePageIndex,
                pageSize: safePageSize,
                totalCommits: commits.count,
                hasMorePages: false
            )
        }

        var rowIndexByOID: [String: Int] = Dictionary(minimumCapacity: commits.count)
        for (index, commit) in commits.enumerated() {
            if rowIndexByOID[commit.oid] == nil {
                rowIndexByOID[commit.oid] = index
            }
        }

        let headOID = head.currentOID
        var activeLanes: [String?] = []
        var pageNodes: [GraphNodeLayout] = []
        pageNodes.reserveCapacity(endIndex - startIndex)

        var maxObservedLaneIndex = 0

        for rowIndex in 0..<endIndex {
            let commit = commits[rowIndex]

            // 1. Find lanes currently expecting this commit, or allocate lowest free slot.
            let matchingLanes = activeLanes.indices.filter { activeLanes[$0] == commit.oid }
            let commitLane: Int
            if let firstMatching = matchingLanes.first {
                commitLane = firstMatching
                for extraLane in matchingLanes.dropFirst() {
                    activeLanes[extraLane] = nil
                }
            } else if let freeLane = activeLanes.firstIndex(where: { $0 == nil }) {
                commitLane = freeLane
            } else {
                activeLanes.append(nil)
                commitLane = activeLanes.count - 1
            }

            // Clear the expectation for this commit now that it is placed.
            activeLanes[commitLane] = nil

            // 2. Capture lanes continuing straight through this row before mutating for parents.
            var passthroughLanes: [PassthroughLane] = []
            for laneIndex in activeLanes.indices where laneIndex != commitLane {
                if activeLanes[laneIndex] != nil {
                    passthroughLanes.append(
                        PassthroughLane(
                            laneIndex: laneIndex,
                            paletteRole: LanePaletteRole.forLane(laneIndex),
                            strokeStyle: EdgeStrokeStyle.forLane(laneIndex)
                        )
                    )
                }
            }

            // 3. Connect outgoing edges to parents and reserve lanes for in-history parents.
            var outgoingEdges: [GraphEdgeSegment] = []
            outgoingEdges.reserveCapacity(max(1, commit.parentOIDs.count))

            for (parentIndex, parentOID) in commit.parentOIDs.enumerated() {
                let isSecondary = parentIndex > 0
                let targetRow = rowIndexByOID[parentOID]
                let parentAppearsLater = targetRow.map { $0 > rowIndex } ?? false

                if let targetRow {
                    let continuation: BoundaryContinuation? = targetRow >= endIndex
                        ? .parentOnNextPage(parentOID: parentOID)
                        : nil

                    let targetLane: Int
                    if parentAppearsLater {
                        if let existingLane = activeLanes.firstIndex(where: { $0 == parentOID }) {
                            targetLane = existingLane
                        } else if !isSecondary && activeLanes[commitLane] == nil {
                            activeLanes[commitLane] = parentOID
                            targetLane = commitLane
                        } else if let freeLane = activeLanes.firstIndex(where: { $0 == nil }) {
                            activeLanes[freeLane] = parentOID
                            targetLane = freeLane
                        } else {
                            activeLanes.append(parentOID)
                            targetLane = activeLanes.count - 1
                        }
                    } else {
                        targetLane = commitLane
                    }

                    let edgeColorLane = isSecondary ? targetLane : commitLane
                    outgoingEdges.append(
                        GraphEdgeSegment(
                            fromCommitOID: commit.oid,
                            toCommitOID: parentOID,
                            fromLane: commitLane,
                            toLane: targetLane,
                            isMergeSecondaryEdge: isSecondary,
                            paletteRole: LanePaletteRole.forLane(edgeColorLane),
                            strokeStyle: EdgeStrokeStyle.forLane(edgeColorLane),
                            continuation: continuation
                        )
                    )
                } else {
                    let continuation: BoundaryContinuation = commit.unavailableShallowParentOIDs.contains(parentOID)
                        ? .unavailableShallowParent(parentOID: parentOID)
                        : .parentOutsidePeriod(parentOID: parentOID)

                    outgoingEdges.append(
                        GraphEdgeSegment(
                            fromCommitOID: commit.oid,
                            toCommitOID: parentOID,
                            fromLane: commitLane,
                            toLane: commitLane,
                            isMergeSecondaryEdge: isSecondary,
                            paletteRole: LanePaletteRole.forLane(commitLane),
                            strokeStyle: EdgeStrokeStyle.forLane(commitLane),
                            continuation: continuation
                        )
                    )
                }
            }

            // Defensive handling if a shallow boundary marks an unavailable parent not listed in parentOIDs.
            for shallowOID in commit.unavailableShallowParentOIDs.sorted() where !commit.parentOIDs.contains(shallowOID) {
                outgoingEdges.append(
                    GraphEdgeSegment(
                        fromCommitOID: commit.oid,
                        toCommitOID: shallowOID,
                        fromLane: commitLane,
                        toLane: commitLane,
                        isMergeSecondaryEdge: false,
                        paletteRole: LanePaletteRole.forLane(commitLane),
                        strokeStyle: EdgeStrokeStyle.forLane(commitLane),
                        continuation: .unavailableShallowParent(parentOID: shallowOID)
                    )
                )
            }

            if rowIndex >= startIndex {
                let isHead = (headOID == commit.oid)
                let paletteRole = LanePaletteRole.forLane(commitLane)
                let strokeStyle = EdgeStrokeStyle.forLane(commitLane)
                let glyphShape = Self.glyphShape(for: commit, isHead: isHead)
                let summary = Self.buildAccessibilitySummary(
                    commit: commit,
                    laneIndex: commitLane,
                    isHead: isHead,
                    glyphShape: glyphShape,
                    outgoingEdges: outgoingEdges
                )

                maxObservedLaneIndex = max(maxObservedLaneIndex, commitLane)
                for passthrough in passthroughLanes {
                    maxObservedLaneIndex = max(maxObservedLaneIndex, passthrough.laneIndex)
                }
                for edge in outgoingEdges {
                    maxObservedLaneIndex = max(maxObservedLaneIndex, max(edge.fromLane, edge.toLane))
                }

                pageNodes.append(
                    GraphNodeLayout(
                        commit: commit,
                        rowIndex: rowIndex,
                        laneIndex: commitLane,
                        activePassthroughLanes: passthroughLanes,
                        paletteRole: paletteRole,
                        glyphShape: glyphShape,
                        strokeStyle: strokeStyle,
                        isHead: isHead,
                        outgoingEdges: outgoingEdges,
                        accessibilitySummary: summary
                    )
                )
            }
        }

        return GraphLayoutPage(
            nodes: pageNodes,
            maxLaneCount: max(1, maxObservedLaneIndex + 1),
            pageIndex: safePageIndex,
            pageSize: safePageSize,
            totalCommits: commits.count,
            hasMorePages: endIndex < commits.count
        )
    }

    private static func glyphShape(for commit: CommitRecord, isHead: Bool) -> NodeGlyphShape {
        if isHead {
            return .hexagon
        }
        if commit.isShallowBoundary {
            return .roundedSquare
        }
        if commit.isMerge {
            return .diamond
        }
        return .circle
    }

    private static func buildAccessibilitySummary(
        commit: CommitRecord,
        laneIndex: Int,
        isHead: Bool,
        glyphShape: NodeGlyphShape,
        outgoingEdges: [GraphEdgeSegment]
    ) -> String {
        var parts: [String] = []
        if isHead {
            parts.append("HEAD")
        }
        if commit.isShallowBoundary {
            parts.append("Shallow boundary commit")
        } else if commit.isMerge {
            parts.append("Merge commit")
        } else {
            parts.append(glyphShape.legendLabel)
        }
        parts.append(commit.shortOID)
        parts.append(commit.subject)
        parts.append("by \(commit.authorName)")
        if !commit.refBadges.isEmpty {
            let refNames = commit.refBadges.map(\.name).joined(separator: ", ")
            parts.append("refs: \(refNames)")
        }
        parts.append("lane \(laneIndex + 1)")
        let continuations = outgoingEdges.compactMap { $0.continuation?.label }
        if !continuations.isEmpty {
            parts.append(continuations.joined(separator: "; "))
        }
        return parts.joined(separator: ", ")
    }
}
