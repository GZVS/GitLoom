import Foundation

/// Color palette role assigned deterministically per graph lane.
public enum LanePaletteRole: String, Sendable, Equatable, Hashable, CaseIterable {
    case mint
    case amber
    case lilac
    case sky
    case coral
    case sage

    public static func forLane(_ laneIndex: Int) -> LanePaletteRole {
        let all = Self.allCases
        return all[abs(laneIndex) % all.count]
    }
}

/// Non-color node shape signifier supporting grayscale legibility and accessibility.
public enum NodeGlyphShape: String, Sendable, Equatable, Hashable {
    case circle
    case diamond
    case roundedSquare
    case hexagon

    public var legendLabel: String {
        switch self {
        case .circle: return "Commit"
        case .diamond: return "Merge"
        case .roundedSquare: return "Boundary"
        case .hexagon: return "HEAD"
        }
    }
}

/// Non-color edge stroke pattern distinguishing lanes in grayscale and print.
public enum EdgeStrokeStyle: String, Sendable, Equatable, Hashable, CaseIterable {
    case solid
    case dashed
    case dashDot
    case dotted

    public static func forLane(_ laneIndex: Int) -> EdgeStrokeStyle {
        let all = Self.allCases
        return all[abs(laneIndex) % all.count]
    }

    public var legendLabel: String {
        switch self {
        case .solid: return "Solid"
        case .dashed: return "Dashed"
        case .dashDot: return "Dash-dot"
        case .dotted: return "Dotted"
        }
    }
}

/// Explicit boundary continuation when a commit's parent is absent from the visible graph slice.
public enum BoundaryContinuation: Sendable, Equatable, Hashable {
    case parentOutsidePeriod(parentOID: String)
    case parentOnNextPage(parentOID: String)
    case unavailableShallowParent(parentOID: String)

    public var label: String {
        switch self {
        case .parentOutsidePeriod(let oid):
            return "Continues before period (\(String(oid.prefix(7))))"
        case .parentOnNextPage(let oid):
            return "Continues on next page (\(String(oid.prefix(7))))"
        case .unavailableShallowParent(let oid):
            return "Shallow history boundary — parent \(String(oid.prefix(7))) unavailable"
        }
    }
}

/// Vertical rail passing through a row for a branch lane continuing across intermediate rows.
public struct PassthroughLane: Sendable, Equatable, Hashable {
    public let laneIndex: Int
    public let paletteRole: LanePaletteRole
    public let strokeStyle: EdgeStrokeStyle

    public init(laneIndex: Int, paletteRole: LanePaletteRole, strokeStyle: EdgeStrokeStyle) {
        self.laneIndex = laneIndex
        self.paletteRole = paletteRole
        self.strokeStyle = strokeStyle
    }
}

/// Directed edge from a commit node to a parent commit or boundary continuation.
public struct GraphEdgeSegment: Sendable, Equatable, Hashable {
    public let fromCommitOID: String
    public let toCommitOID: String?
    public let fromLane: Int
    public let toLane: Int
    public let isMergeSecondaryEdge: Bool
    public let paletteRole: LanePaletteRole
    public let strokeStyle: EdgeStrokeStyle
    public let continuation: BoundaryContinuation?

    public init(
        fromCommitOID: String,
        toCommitOID: String?,
        fromLane: Int,
        toLane: Int,
        isMergeSecondaryEdge: Bool,
        paletteRole: LanePaletteRole,
        strokeStyle: EdgeStrokeStyle,
        continuation: BoundaryContinuation? = nil
    ) {
        self.fromCommitOID = fromCommitOID
        self.toCommitOID = toCommitOID
        self.fromLane = fromLane
        self.toLane = toLane
        self.isMergeSecondaryEdge = isMergeSecondaryEdge
        self.paletteRole = paletteRole
        self.strokeStyle = strokeStyle
        self.continuation = continuation
    }
}

/// Positioned graph row for a single commit.
public struct GraphNodeLayout: Sendable, Equatable, Identifiable {
    public var id: String { commit.oid }
    public let commit: CommitRecord
    public let rowIndex: Int
    public let laneIndex: Int
    public let activePassthroughLanes: [PassthroughLane]
    public let paletteRole: LanePaletteRole
    public let glyphShape: NodeGlyphShape
    public let strokeStyle: EdgeStrokeStyle
    public let isHead: Bool
    public let outgoingEdges: [GraphEdgeSegment]
    public let accessibilitySummary: String

    public init(
        commit: CommitRecord,
        rowIndex: Int,
        laneIndex: Int,
        activePassthroughLanes: [PassthroughLane],
        paletteRole: LanePaletteRole,
        glyphShape: NodeGlyphShape,
        strokeStyle: EdgeStrokeStyle,
        isHead: Bool,
        outgoingEdges: [GraphEdgeSegment],
        accessibilitySummary: String
    ) {
        self.commit = commit
        self.rowIndex = rowIndex
        self.laneIndex = laneIndex
        self.activePassthroughLanes = activePassthroughLanes
        self.paletteRole = paletteRole
        self.glyphShape = glyphShape
        self.strokeStyle = strokeStyle
        self.isHead = isHead
        self.outgoingEdges = outgoingEdges
        self.accessibilitySummary = accessibilitySummary
    }
}

/// Paginated deterministic branch graph layout ready for UI and PDF rendering.
public struct GraphLayoutPage: Sendable, Equatable {
    public let nodes: [GraphNodeLayout]
    public let maxLaneCount: Int
    public let pageIndex: Int
    public let pageSize: Int
    public let totalCommits: Int
    public let hasMorePages: Bool

    public init(
        nodes: [GraphNodeLayout],
        maxLaneCount: Int,
        pageIndex: Int,
        pageSize: Int,
        totalCommits: Int,
        hasMorePages: Bool
    ) {
        self.nodes = nodes
        self.maxLaneCount = max(1, maxLaneCount)
        self.pageIndex = pageIndex
        self.pageSize = pageSize
        self.totalCommits = totalCommits
        self.hasMorePages = hasMorePages
    }
}
