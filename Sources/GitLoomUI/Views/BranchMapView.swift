import SwiftUI
import GitLoomCore

/// Full-width focal branch graph rendering deterministic lanes, smooth Bezier forks/merges,
/// non-color node shapes & edge stroke patterns, ref pills, and boundary continuations.
public struct BranchMapView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            if let snapshot = store.snapshot, let page = store.graphPage {
                if page.nodes.isEmpty {
                    emptyHistoryView(snapshot: snapshot)
                } else {
                    graphList(page: page)
                }
            }
        }
        .gitLoomCard(cornerRadius: 12, padding: 14)
        .focusable()
        .onKeyPress(.upArrow) {
            store.selectPreviousCommit()
            return .handled
        }
        .onKeyPress(.downArrow) {
            store.selectNextCommit()
            return .handled
        }
        .onKeyPress(.home) {
            store.selectHeadCommit()
            return .handled
        }
        .task(id: store.newlyArrivedCommitOIDs) {
            guard !store.newlyArrivedCommitOIDs.isEmpty else { return }
            let delayNanoseconds: UInt64 = reduceMotion ? 800_000_000 : 1_500_000_000
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            store.clearNewlyArrivedCommits()
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Label("Branch Map", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.headline.weight(.semibold))
                .foregroundStyle(GitLoomTheme.primaryInk)

            if let page = store.graphPage {
                Text("Showing \(page.nodes.count) of \(page.totalCommits)")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }

            Spacer()

            legendStrip
        }
    }

    private var legendStrip: some View {
        HStack(spacing: 12) {
            legendShapeItem(.hexagon, label: NodeGlyphShape.hexagon.legendLabel, color: GitLoomTheme.mint)
            legendShapeItem(.diamond, label: NodeGlyphShape.diamond.legendLabel, color: GitLoomTheme.amber)
            legendShapeItem(.roundedSquare, label: NodeGlyphShape.roundedSquare.legendLabel, color: GitLoomTheme.lilac)
            legendShapeItem(.circle, label: NodeGlyphShape.circle.legendLabel, color: GitLoomTheme.primaryInk)

            if differentiateWithoutColor {
                Divider()
                    .frame(height: 12)
                ForEach(EdgeStrokeStyle.allCases, id: \.self) { style in
                    HStack(spacing: 4) {
                        strokeSample(style)
                        Text(style.legendLabel)
                            .font(.caption2)
                            .foregroundStyle(GitLoomTheme.mutedSage)
                    }
                }
            }
        }
    }

    private func legendShapeItem(_ shape: NodeGlyphShape, label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let path = Self.glyphPath(shape: shape, center: center, radius: 4.5)
                context.fill(path, with: .color(GitLoomTheme.canvas))
                context.stroke(path, with: .color(color), lineWidth: 1.6)
            }
            .frame(width: 12, height: 12)

            Text(label)
                .font(.caption2)
                .foregroundStyle(GitLoomTheme.mutedSage)
        }
    }

    private func strokeSample(_ style: EdgeStrokeStyle) -> some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(
                path,
                with: .color(GitLoomTheme.primaryInk),
                style: GitLoomTheme.strokeStyle(for: style, lineWidth: 1.6)
            )
        }
        .frame(width: 18, height: 10)
    }

    private func emptyHistoryView(snapshot: RepositorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .unborn(let branchName) = snapshot.head {
                Label(
                    "Empty repository on unborn branch \(branchName) — history begins at the first commit.",
                    systemImage: "sparkles"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(GitLoomTheme.primaryInk)
                Text("Check Working Tree Changes below to see untracked or staged files before your initial commit.")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            } else {
                Label(
                    "No commits in \(snapshot.period.formattedRangeLabel).",
                    systemImage: "calendar.badge.exclamationmark"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(GitLoomTheme.primaryInk)

                if let latestDate = snapshot.latestCommitDate {
                    Text("Latest commit in this repository was on \(BranchMapRowView.dateFormatter.string(from: latestDate)).")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)

                    Button {
                        Task { await store.jumpToLatestActivity() }
                    } label: {
                        Label("Show Latest 7 Days of Commits", systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(GitLoomTheme.mint)
                    .foregroundStyle(GitLoomTheme.canvas)
                    .padding(.top, 4)
                } else {
                    Text("Expand the reporting period above to inspect earlier commits.")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(GitLoomTheme.surfaceElevated)
        )
    }

    private func graphList(page: GraphLayoutPage) -> some View {
        let incomingByRow = Self.computeIncomingLaneStyles(for: page.nodes)

        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(page.nodes.enumerated()), id: \.element.id) { index, node in
                        let isSelected = store.selectedCommitOID == node.commit.oid
                        let isNewlyArrived = store.newlyArrivedCommitOIDs.contains(node.commit.oid)
                        let incoming = incomingByRow[index][node.laneIndex]

                        BranchMapRowView(
                            node: node,
                            maxLaneCount: page.maxLaneCount,
                            incomingLaneStyle: incoming,
                            isSelected: isSelected,
                            isNewlyArrived: isNewlyArrived,
                            reduceMotion: reduceMotion,
                            differentiateWithoutColor: differentiateWithoutColor
                        ) {
                            // Direct selection keeps the graph at its current scroll position.
                            store.selectCommit(node.commit.oid)
                        }
                        .id(node.commit.oid)
                    }

                    if page.hasMorePages {
                        HStack {
                            Spacer()
                            Button {
                                store.loadMoreCommits()
                            } label: {
                                Label(
                                    "Load more commits (\(page.totalCommits - page.nodes.count) remaining)",
                                    systemImage: "arrow.down.circle"
                                )
                            }
                            .buttonStyle(.bordered)
                            .tint(GitLoomTheme.mint)
                            .padding(.vertical, 12)
                            Spacer()
                        }
                    }
                }
            }
            .onChange(of: store.graphRevealRequest, initial: true) { _, request in
                if let oid = request?.oid, oid == store.selectedCommitOID {
                    scroll.scrollTo(oid, anchor: .center)
                }
            }
        }
        .frame(minHeight: 240, maxHeight: 420)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(GitLoomTheme.canvas.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(GitLoomTheme.elevatedBorder, lineWidth: 1)
        )
    }

    // MARK: - Graph Geometry Helpers

    static func computeIncomingLaneStyles(
        for nodes: [GraphNodeLayout]
    ) -> [[Int: (LanePaletteRole, EdgeStrokeStyle)]] {
        guard !nodes.isEmpty else { return [] }
        var result: [[Int: (LanePaletteRole, EdgeStrokeStyle)]] = Array(repeating: [:], count: nodes.count)
        for index in 1..<nodes.count {
            let prev = nodes[index - 1]
            var map: [Int: (LanePaletteRole, EdgeStrokeStyle)] = [:]
            for pt in prev.activePassthroughLanes {
                map[pt.laneIndex] = (pt.paletteRole, pt.strokeStyle)
            }
            for edge in prev.outgoingEdges where edge.continuation == nil {
                map[edge.toLane] = (edge.paletteRole, edge.strokeStyle)
            }
            result[index] = map
        }
        return result
    }

    static func glyphPath(shape: NodeGlyphShape, center: CGPoint, radius: CGFloat) -> Path {
        switch shape {
        case .circle:
            let rect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            return Path(ellipseIn: rect)

        case .diamond:
            var path = Path()
            let r = radius * 1.15
            path.move(to: CGPoint(x: center.x, y: center.y - r))
            path.addLine(to: CGPoint(x: center.x + r, y: center.y))
            path.addLine(to: CGPoint(x: center.x, y: center.y + r))
            path.addLine(to: CGPoint(x: center.x - r, y: center.y))
            path.closeSubpath()
            return path

        case .roundedSquare:
            let side = radius * 1.9
            let rect = CGRect(
                x: center.x - side / 2,
                y: center.y - side / 2,
                width: side,
                height: side
            )
            return Path(roundedRect: rect, cornerRadius: 2.5)

        case .hexagon:
            var path = Path()
            let r = radius * 1.18
            for vertex in 0..<6 {
                let angle = (CGFloat(vertex) * .pi / 3.0) - (.pi / 6.0)
                let point = CGPoint(
                    x: center.x + cos(angle) * r,
                    y: center.y + sin(angle) * r
                )
                if vertex == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
            path.closeSubpath()
            return path
        }
    }
}

private struct BranchMapRowView: View {
    let node: GraphNodeLayout
    let maxLaneCount: Int
    let incomingLaneStyle: (LanePaletteRole, EdgeStrokeStyle)?
    let isSelected: Bool
    let isNewlyArrived: Bool
    let reduceMotion: Bool
    let differentiateWithoutColor: Bool
    let onSelect: () -> Void

    @State private var pulseOpacity: Double = 0.0

    private let laneSpacing: CGFloat = 20
    private let leftPadding: CGFloat = 16

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 10) {
                railCanvas
                    .frame(width: CGFloat(max(1, maxLaneCount)) * laneSpacing + 16)
                    .frame(maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        if node.isHead {
                            Text("HEAD")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(GitLoomTheme.canvas)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(GitLoomTheme.mint))
                        }

                        ForEach(node.commit.refBadges) { badge in
                            refPill(badge)
                        }

                        Text(node.commit.subject)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(GitLoomTheme.primaryInk)
                            .lineLimit(1)

                        if isNewlyArrived {
                            Text("NEW")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(GitLoomTheme.canvas)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(GitLoomTheme.sage))
                        }

                        Spacer(minLength: 4)
                    }

                    HStack(spacing: 10) {
                        Text(node.commit.shortOID)
                            .font(.caption.monospaced())
                            .foregroundStyle(GitLoomTheme.color(for: node.paletteRole))

                        Text(node.commit.authorName)
                            .font(.caption)
                            .foregroundStyle(GitLoomTheme.mutedSage)
                            .lineLimit(1)

                        Text(Self.dateFormatter.string(from: node.commit.committerDate))
                            .font(.caption)
                            .foregroundStyle(GitLoomTheme.mutedSage)

                        if node.commit.isMerge {
                            Text("Merge (\(node.commit.parentOIDs.count) parents)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(GitLoomTheme.amber)
                        }
                    }

                    let continuations = node.outgoingEdges.compactMap(\.continuation)
                    if !continuations.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(continuations.enumerated()), id: \.offset) { _, continuation in
                                continuationBadge(continuation)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.vertical, 8)
                .padding(.trailing, 10)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(rowBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(GitLoomTheme.elevatedBorder.opacity(0.45))
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(node.accessibilitySummary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .onAppear {
            if isNewlyArrived && !reduceMotion {
                pulseOpacity = 0.38
                withAnimation(.easeOut(duration: 1.2)) {
                    pulseOpacity = 0.0
                }
            }
        }
    }

    private var rowBackground: some View {
        ZStack {
            if isSelected {
                GitLoomTheme.surfaceElevated
            } else {
                Color.clear
            }
            if isNewlyArrived {
                GitLoomTheme.mint.opacity(reduceMotion ? 0.14 : pulseOpacity)
            }
        }
    }

    private var railCanvas: some View {
        Canvas { context, size in
            let midY = size.height / 2

            // 1. Continuous passthrough lanes across the full height of this row
            for pt in node.activePassthroughLanes {
                let x = xPosition(for: pt.laneIndex)
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                let color = differentiateWithoutColor
                    ? GitLoomTheme.primaryInk.opacity(0.85)
                    : GitLoomTheme.color(for: pt.paletteRole)
                context.stroke(
                    path,
                    with: .color(color),
                    style: GitLoomTheme.strokeStyle(for: pt.strokeStyle)
                )
            }

            // 2. Incoming vertical edge from top of row to node center
            let commitX = xPosition(for: node.laneIndex)
            if let incoming = incomingLaneStyle {
                var inPath = Path()
                inPath.move(to: CGPoint(x: commitX, y: 0))
                inPath.addLine(to: CGPoint(x: commitX, y: midY))
                let color = differentiateWithoutColor
                    ? GitLoomTheme.primaryInk
                    : GitLoomTheme.color(for: incoming.0)
                context.stroke(
                    inPath,
                    with: .color(color),
                    style: GitLoomTheme.strokeStyle(for: incoming.1)
                )
            }

            // 3. Outgoing parent edges (Bezier curves or boundary stubs)
            for edge in node.outgoingEdges {
                let fromX = xPosition(for: edge.fromLane)
                let toX = xPosition(for: edge.toLane)
                let edgeColor = differentiateWithoutColor
                    ? GitLoomTheme.primaryInk
                    : GitLoomTheme.color(for: edge.paletteRole)

                if edge.continuation != nil {
                    var stub = Path()
                    stub.move(to: CGPoint(x: fromX, y: midY))
                    stub.addLine(to: CGPoint(x: fromX, y: size.height - 5))
                    context.stroke(
                        stub,
                        with: .color(edgeColor),
                        style: GitLoomTheme.strokeStyle(for: .dotted)
                    )
                    var cap = Path()
                    cap.move(to: CGPoint(x: fromX - 4, y: size.height - 5))
                    cap.addLine(to: CGPoint(x: fromX + 4, y: size.height - 5))
                    context.stroke(cap, with: .color(edgeColor), lineWidth: 1.8)
                } else {
                    var path = Path()
                    path.move(to: CGPoint(x: fromX, y: midY))
                    if edge.fromLane == edge.toLane {
                        path.addLine(to: CGPoint(x: toX, y: size.height))
                    } else {
                        let dy = size.height - midY
                        path.addCurve(
                            to: CGPoint(x: toX, y: size.height),
                            control1: CGPoint(x: fromX, y: midY + dy * 0.6),
                            control2: CGPoint(x: toX, y: midY + dy * 0.4)
                        )
                    }
                    context.stroke(
                        path,
                        with: .color(edgeColor),
                        style: GitLoomTheme.strokeStyle(for: edge.strokeStyle)
                    )
                }
            }

            // 4. Commit node glyph
            let center = CGPoint(x: commitX, y: midY)
            let radius: CGFloat = (node.isHead || isSelected) ? 7.0 : 5.8
            let nodeColor = differentiateWithoutColor
                ? GitLoomTheme.primaryInk
                : GitLoomTheme.color(for: node.paletteRole)

            if isSelected {
                let halo = BranchMapView.glyphPath(
                    shape: node.glyphShape,
                    center: center,
                    radius: radius + 3.0
                )
                context.stroke(halo, with: .color(GitLoomTheme.primaryInk.opacity(0.65)), lineWidth: 1.5)
            }

            let glyph = BranchMapView.glyphPath(
                shape: node.glyphShape,
                center: center,
                radius: radius
            )
            context.fill(glyph, with: .color((node.isHead || isSelected) ? nodeColor : GitLoomTheme.canvas))
            context.stroke(
                glyph,
                with: .color(isSelected ? GitLoomTheme.primaryInk : nodeColor),
                lineWidth: 2.2
            )
        }
    }

    private func xPosition(for lane: Int) -> CGFloat {
        leftPadding + CGFloat(lane) * laneSpacing
    }

    private func refPill(_ badge: RefBadge) -> some View {
        let tint: Color = switch badge.kind {
        case .head: GitLoomTheme.mint
        case .localBranch: badge.isCurrentHead ? GitLoomTheme.mint : GitLoomTheme.amber
        case .remoteTrackingBranch: GitLoomTheme.sky
        case .tag: GitLoomTheme.lilac
        }

        return HStack(spacing: 3) {
            if badge.kind == .tag {
                Image(systemName: "tag.fill")
                    .font(.system(size: 8))
            }
            Text(badge.name)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 0.8))
    }

    private func continuationBadge(_ continuation: BoundaryContinuation) -> some View {
        let (icon, tint): (String, Color) = switch continuation {
        case .unavailableShallowParent:
            ("scissors", GitLoomTheme.coral)
        case .parentOutsidePeriod:
            ("clock.arrow.circlepath", GitLoomTheme.mutedSage)
        case .parentOnNextPage:
            ("arrow.down.circle", GitLoomTheme.sky)
        }

        return Label(continuation.label, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.12)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 0.8))
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}
