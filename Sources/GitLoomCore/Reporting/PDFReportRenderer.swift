import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Errors raised during CoreGraphics / CoreText PDF rendering.
public enum PDFRenderError: Error, Equatable, LocalizedError, Sendable {
    case failedToCreateDataConsumer
    case failedToCreatePDFContext
    case emptyRenderedOutput

    public var errorDescription: String? {
        switch self {
        case .failedToCreateDataConsumer:
            return "Unable to allocate PDF output buffer."
        case .failedToCreatePDFContext:
            return "Unable to initialize PDF graphics context."
        case .emptyRenderedOutput:
            return "PDF rendering produced an empty document."
        }
    }
}

/// Renders an `ImmutableReportPayload` into a multi-page, grayscale-friendly US Letter vector PDF.
///
/// Reads zero repository state and enforces PDF metadata hygiene (`GL-07`): only `kCGPDFContextCreator`
/// and a non-leaking `kCGPDFContextTitle` are emitted; author, subject, and keywords are never set.
public struct PDFReportRenderer: Sendable {
    private enum Metrics {
        static let pageWidth: CGFloat = 612
        static let pageHeight: CGFloat = 792
        static let margin: CGFloat = 48
        static let contentWidth: CGFloat = pageWidth - (margin * 2) // 516 pt
        static let topY: CGFloat = pageHeight - margin              // 744 pt
        static let bottomLimitY: CGFloat = 64
        static let footerRuleY: CGFloat = 48
        static let footerTextY: CGFloat = 28
    }

    private enum Palette {
        static let bannerFill = NSColor(calibratedRed: 0.071, green: 0.169, blue: 0.129, alpha: 1.0) // #122B21
        static let inkPrimary = NSColor(calibratedWhite: 0.10, alpha: 1.0)
        static let inkSecondary = NSColor(calibratedWhite: 0.32, alpha: 1.0)
        static let inkMuted = NSColor(calibratedWhite: 0.45, alpha: 1.0)
        static let surfaceTint = NSColor(calibratedWhite: 0.955, alpha: 1.0)
        static let noticeFill = NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.91, alpha: 1.0)
        static let noticeBorder = NSColor(calibratedRed: 0.72, green: 0.56, blue: 0.24, alpha: 1.0)
        static let rule = NSColor(calibratedWhite: 0.82, alpha: 1.0)
        static let barTrack = NSColor(calibratedWhite: 0.90, alpha: 1.0)
        static let barAdditions = NSColor(calibratedRed: 0.06, green: 0.46, blue: 0.43, alpha: 1.0)
        static let barDeletions = NSColor(calibratedWhite: 0.48, alpha: 1.0)

        static func color(for role: LanePaletteRole) -> NSColor {
            switch role {
            case .mint: return NSColor(calibratedRed: 0.06, green: 0.46, blue: 0.43, alpha: 1.0)
            case .amber: return NSColor(calibratedRed: 0.71, green: 0.33, blue: 0.04, alpha: 1.0)
            case .lilac: return NSColor(calibratedRed: 0.43, green: 0.16, blue: 0.85, alpha: 1.0)
            case .sky: return NSColor(calibratedRed: 0.01, green: 0.41, blue: 0.63, alpha: 1.0)
            case .coral: return NSColor(calibratedRed: 0.75, green: 0.07, blue: 0.24, alpha: 1.0)
            case .sage: return NSColor(calibratedRed: 0.25, green: 0.38, blue: 0.07, alpha: 1.0)
            }
        }
    }

    public init() {}

    public static func render(payload: ImmutableReportPayload) throws -> Data {
        let totalPages = renderDocument(payload: payload, context: nil, totalPages: nil)

        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            throw PDFRenderError.failedToCreateDataConsumer
        }

        var mediaBox = CGRect(x: 0, y: 0, width: Metrics.pageWidth, height: Metrics.pageHeight)
        let title = payload.options.effectiveOmitRepositoryName
            ? "GitLoom Repository Activity Report"
            : "GitLoom Snapshot — \(payload.repositoryDisplayName)"

        // GL-07 metadata hygiene: never set kCGPDFContextAuthor, kCGPDFContextSubject, or kCGPDFContextKeywords.
        let auxiliaryInfo: [String: Any] = [
            kCGPDFContextCreator as String: "GitLoom",
            kCGPDFContextTitle as String: title
        ]

        guard let context = CGContext(
            consumer: consumer,
            mediaBox: &mediaBox,
            auxiliaryInfo as CFDictionary
        ) else {
            throw PDFRenderError.failedToCreatePDFContext
        }

        _ = renderDocument(payload: payload, context: context, totalPages: totalPages)
        context.closePDF()

        let data = mutableData as Data
        guard !data.isEmpty else {
            throw PDFRenderError.emptyRenderedOutput
        }
        return data
    }

    // MARK: - Two-Pass Document Layout

    private final class PageCanvas {
        let context: CGContext?
        let totalPages: Int?
        let headerTitle: String
        private(set) var currentPageIndex: Int = 0
        var cursorY: CGFloat = Metrics.topY

        init(context: CGContext?, totalPages: Int?, headerTitle: String) {
            self.context = context
            self.totalPages = totalPages
            self.headerTitle = headerTitle
        }

        func beginFirstPage() {
            currentPageIndex = 1
            context?.beginPDFPage(nil)
            cursorY = Metrics.topY
        }

        func ensureSpace(_ requiredHeight: CGFloat, onPageBreak continuation: (() -> Void)? = nil) {
            if cursorY - requiredHeight >= Metrics.bottomLimitY {
                return
            }
            endCurrentPage()
            beginContinuationPage()
            continuation?()
        }

        func finishDocument() {
            if currentPageIndex > 0 {
                endCurrentPage()
            }
        }

        private func beginContinuationPage() {
            currentPageIndex += 1
            context?.beginPDFPage(nil)
            cursorY = Metrics.topY
            drawRunningTopHeader()
        }

        private func drawRunningTopHeader() {
            let label = makeAttributed(
                "GitLoom Snapshot — \(headerTitle)",
                font: .systemFont(ofSize: 8.5, weight: .medium),
                color: Palette.inkMuted
            )
            let rect = CGRect(x: Metrics.margin, y: Metrics.topY - 12, width: Metrics.contentWidth, height: 14)
            drawAttributed(label, in: rect, context: context)
            drawHorizontalLine(
                y: Metrics.topY - 16,
                xStart: Metrics.margin,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule,
                lineWidth: 0.5,
                context: context
            )
            cursorY = Metrics.topY - 24
        }

        private func endCurrentPage() {
            drawHorizontalLine(
                y: Metrics.footerRuleY,
                xStart: Metrics.margin,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule,
                lineWidth: 0.5,
                context: context
            )
            let leftText = makeAttributed(
                "Generated by GitLoom (offline local snapshot)",
                font: .systemFont(ofSize: 8, weight: .regular),
                color: Palette.inkMuted
            )
            drawAttributed(
                leftText,
                in: CGRect(x: Metrics.margin, y: Metrics.footerTextY, width: 320, height: 14),
                context: context
            )

            let total = totalPages ?? currentPageIndex
            let pageText = makeAttributed(
                "Page \(currentPageIndex) of \(total)",
                font: .systemFont(ofSize: 8.5, weight: .medium),
                color: Palette.inkSecondary,
                alignment: .right
            )
            drawAttributed(
                pageText,
                in: CGRect(x: Metrics.margin + 320, y: Metrics.footerTextY, width: Metrics.contentWidth - 320, height: 14),
                context: context
            )

            context?.endPDFPage()
        }
    }

    private static func renderDocument(
        payload: ImmutableReportPayload,
        context: CGContext?,
        totalPages: Int?
    ) -> Int {
        let canvas = PageCanvas(
            context: context,
            totalPages: totalPages,
            headerTitle: payload.repositoryDisplayName
        )
        canvas.beginFirstPage()

        drawReportHeader(payload: payload, canvas: canvas)

        if payload.options.includeSummarySection {
            drawSummarySection(payload: payload, canvas: canvas)
        }
        if payload.options.effectiveIncludeBranchGraph {
            drawBranchGraphSection(payload: payload, canvas: canvas)
        }
        if payload.options.includeFolderActivitySection {
            drawFolderActivitySection(payload: payload, canvas: canvas)
        }
        if payload.options.effectiveIncludeSelectedCommit {
            drawSelectedCommitSection(payload: payload, canvas: canvas)
        }
        if payload.options.includeWorkingTreeSection {
            drawWorkingTreeSection(payload: payload, canvas: canvas)
        }

        canvas.finishDocument()
        return canvas.currentPageIndex
    }

    // MARK: - Header Banner & Notices

    private static func drawReportHeader(payload: ImmutableReportPayload, canvas: PageCanvas) {
        let ctx = canvas.context
        let kicker = makeAttributed(
            "GITLOOM SNAPSHOT REPORT",
            font: .systemFont(ofSize: 8.5, weight: .bold),
            color: NSColor(calibratedRed: 0.37, green: 0.92, blue: 0.83, alpha: 1.0)
        )
        let titleAttr = makeAttributed(
            payload.repositoryDisplayName,
            font: .systemFont(ofSize: 18, weight: .bold),
            color: .white,
            lineBreakMode: .byCharWrapping
        )
        let titleHeight = measureHeight(titleAttr, width: Metrics.contentWidth - 28)

        let pathAttr: NSAttributedString? = payload.repositoryPath.map {
            makeAttributed(
                $0,
                font: .monospacedSystemFont(ofSize: 8.5, weight: .regular),
                color: NSColor(calibratedWhite: 0.85, alpha: 1.0),
                lineBreakMode: .byCharWrapping
            )
        }
        let pathHeight = pathAttr.map { measureHeight($0, width: Metrics.contentWidth - 28) + 4 } ?? 0
        let bannerHeight = 14 + 12 + 4 + titleHeight + pathHeight + 12

        let bannerRect = CGRect(
            x: Metrics.margin,
            y: canvas.cursorY - bannerHeight,
            width: Metrics.contentWidth,
            height: bannerHeight
        )
        fillRoundedRect(bannerRect, radius: 6, color: Palette.bannerFill, context: ctx)

        var y = canvas.cursorY - 12
        drawAttributed(
            kicker,
            in: CGRect(x: Metrics.margin + 14, y: y - 12, width: Metrics.contentWidth - 28, height: 14),
            context: ctx
        )
        y -= 16
        drawAttributed(
            titleAttr,
            in: CGRect(x: Metrics.margin + 14, y: y - titleHeight - 2, width: Metrics.contentWidth - 28, height: titleHeight + 4),
            context: ctx
        )
        y -= (titleHeight + 4)
        if let pathAttr {
            let h = measureHeight(pathAttr, width: Metrics.contentWidth - 28)
            drawAttributed(
                pathAttr,
                in: CGRect(x: Metrics.margin + 14, y: y - h - 2, width: Metrics.contentWidth - 28, height: h + 4),
                context: ctx
            )
        }
        canvas.cursorY -= (bannerHeight + 10)

        // Metadata box
        let tz = TimeZone(identifier: payload.timeZoneIdentifier) ?? .current
        let captureText = formatTimestamp(payload.capturedAt, timeZone: tz)
        let rows: [(String, String, String, String)] = [
            ("Reporting Period", payload.periodLabel, "Snapshot Captured", captureText),
            ("Inclusion Basis", "Committer time (\(payload.timeZoneIdentifier))", "Upstream Status", payload.upstreamSummary),
            ("Captured HEAD", payload.headSummary, "Graph Coverage", "\(payload.graphNodes.count) of \(payload.totalGraphCommits) commits")
        ]

        let colWidth = (Metrics.contentWidth - 24) / 2
        var metaHeight: CGFloat = 14
        var rowHeights: [CGFloat] = []
        for row in rows {
            let leftAttr = makeKeyValueAttributed(label: row.0, value: row.1)
            let rightAttr = makeKeyValueAttributed(label: row.2, value: row.3)
            let h = max(measureHeight(leftAttr, width: colWidth - 8), measureHeight(rightAttr, width: colWidth))
            rowHeights.append(h)
            metaHeight += h + 6
        }

        let metaRect = CGRect(
            x: Metrics.margin,
            y: canvas.cursorY - metaHeight,
            width: Metrics.contentWidth,
            height: metaHeight
        )
        fillAndStrokeRoundedRect(metaRect, radius: 4, fill: Palette.surfaceTint, stroke: Palette.rule, lineWidth: 0.75, context: ctx)

        var rowY = canvas.cursorY - 8
        for (idx, row) in rows.enumerated() {
            let h = rowHeights[idx]
            let leftAttr = makeKeyValueAttributed(label: row.0, value: row.1)
            let rightAttr = makeKeyValueAttributed(label: row.2, value: row.3)
            drawAttributed(
                leftAttr,
                in: CGRect(x: Metrics.margin + 10, y: rowY - h - 2, width: colWidth - 8, height: h + 4),
                context: ctx
            )
            drawAttributed(
                rightAttr,
                in: CGRect(x: Metrics.margin + 14 + colWidth, y: rowY - h - 2, width: colWidth, height: h + 4),
                context: ctx
            )
            rowY -= (h + 6)
        }
        canvas.cursorY -= (metaHeight + 12)

        // Coverage / unavailable notices
        var notices: [String] = []
        if let coverage = payload.coverageNote {
            notices.append(coverage)
        }
        notices.append(contentsOf: payload.unavailableNotices)
        if !notices.isEmpty {
            let combined = notices.map { "• \($0)" }.joined(separator: "\n")
            let noticeAttr = makeAttributed(
                combined,
                font: .systemFont(ofSize: 8.5, weight: .regular),
                color: Palette.inkPrimary,
                lineBreakMode: .byWordWrapping
            )
            let textHeight = measureHeight(noticeAttr, width: Metrics.contentWidth - 20)
            let boxHeight = textHeight + 14
            canvas.ensureSpace(boxHeight + 8)
            let boxRect = CGRect(
                x: Metrics.margin,
                y: canvas.cursorY - boxHeight,
                width: Metrics.contentWidth,
                height: boxHeight
            )
            fillAndStrokeRoundedRect(
                boxRect,
                radius: 4,
                fill: Palette.noticeFill,
                stroke: Palette.noticeBorder,
                lineWidth: 0.75,
                context: ctx
            )
            drawAttributed(
                noticeAttr,
                in: CGRect(x: Metrics.margin + 10, y: canvas.cursorY - 7 - textHeight - 2, width: Metrics.contentWidth - 20, height: textHeight + 4),
                context: ctx
            )
            canvas.cursorY -= (boxHeight + 12)
        }
    }

    // MARK: - Summary Section

    private static func drawSummarySection(payload: ImmutableReportPayload, canvas: PageCanvas) {
        let cards: [(String, String)] = [
            ("Commits in range", "\(payload.commitsInRangeCount)"),
            ("Local branch tips in range", "\(payload.localBranchTipsInRangeCount)"),
            ("Merges in range", "\(payload.mergesInRangeCount)"),
            ("Pending paths", "\(payload.pendingPathsCount)")
        ]

        let cardSpacing: CGFloat = 8
        let cardWidth = (Metrics.contentWidth - cardSpacing * 3) / 4
        let cardHeight: CGFloat = 48
        let upstreamAttr = makeKeyValueAttributed(label: "Upstream summary", value: payload.upstreamSummary)
        let upstreamHeight = measureHeight(upstreamAttr, width: Metrics.contentWidth - 20) + 12
        let neededHeight: CGFloat = 28 + cardHeight + 8 + upstreamHeight + 14

        canvas.ensureSpace(neededHeight)
        drawSectionHeader("Summary", canvas: canvas)

        for (index, item) in cards.enumerated() {
            let x = Metrics.margin + CGFloat(index) * (cardWidth + cardSpacing)
            let rect = CGRect(x: x, y: canvas.cursorY - cardHeight, width: cardWidth, height: cardHeight)
            fillAndStrokeRoundedRect(rect, radius: 4, fill: Palette.surfaceTint, stroke: Palette.rule, lineWidth: 0.75, context: canvas.context)

            let valueAttr = makeAttributed(
                item.1,
                font: .systemFont(ofSize: 15, weight: .bold),
                color: Palette.inkPrimary
            )
            let labelAttr = makeAttributed(
                item.0,
                font: .systemFont(ofSize: 8, weight: .medium),
                color: Palette.inkSecondary
            )
            drawAttributed(
                valueAttr,
                in: CGRect(x: x + 8, y: canvas.cursorY - 24, width: cardWidth - 16, height: 20),
                context: canvas.context
            )
            drawAttributed(
                labelAttr,
                in: CGRect(x: x + 8, y: canvas.cursorY - cardHeight + 4, width: cardWidth - 16, height: 18),
                context: canvas.context
            )
        }
        canvas.cursorY -= (cardHeight + 8)

        let upstreamRect = CGRect(x: Metrics.margin, y: canvas.cursorY - upstreamHeight, width: Metrics.contentWidth, height: upstreamHeight)
        fillAndStrokeRoundedRect(upstreamRect, radius: 4, fill: .white, stroke: Palette.rule, lineWidth: 0.75, context: canvas.context)
        drawAttributed(
            upstreamAttr,
            in: CGRect(x: Metrics.margin + 10, y: canvas.cursorY - upstreamHeight + 4, width: Metrics.contentWidth - 20, height: upstreamHeight - 6),
            context: canvas.context
        )
        canvas.cursorY -= (upstreamHeight + 16)
    }

    // MARK: - Branch Graph Section

    private static func drawBranchGraphSection(payload: ImmutableReportPayload, canvas: PageCanvas) {
        let legendHeight: CGFloat = 34
        canvas.ensureSpace(28 + legendHeight + 36)
        drawSectionHeader("Branch Graph", canvas: canvas)
        drawGraphLegend(canvas: canvas)

        if payload.graphNodes.isEmpty {
            let emptyAttr = makeAttributed(
                "No commits in selected period — history begins at the first commit.",
                font: .systemFont(ofSize: 9.5, weight: .regular),
                color: Palette.inkSecondary
            )
            let h = measureHeight(emptyAttr, width: Metrics.contentWidth - 24) + 18
            canvas.ensureSpace(h + 12)
            let rect = CGRect(x: Metrics.margin, y: canvas.cursorY - h, width: Metrics.contentWidth, height: h)
            fillAndStrokeRoundedRect(rect, radius: 4, fill: Palette.surfaceTint, stroke: Palette.rule, lineWidth: 0.75, context: canvas.context)
            drawAttributed(
                emptyAttr,
                in: CGRect(x: Metrics.margin + 12, y: canvas.cursorY - h + 7, width: Metrics.contentWidth - 24, height: h - 12),
                context: canvas.context
            )
            canvas.cursorY -= (h + 16)
            return
        }

        let maxLaneIndex = payload.graphNodes.reduce(0) { currentMax, node in
            let passthroughMax = node.activePassthroughLanes.map(\.laneIndex).max() ?? 0
            let edgeMax = node.outgoingEdges.map { max($0.fromLane, $0.toLane) }.max() ?? 0
            return max(currentMax, node.laneIndex, passthroughMax, edgeMax)
        }
        let laneCount = max(1, maxLaneIndex + 1)
        let laneSpacing: CGFloat = min(14, max(8, 120 / CGFloat(laneCount)))
        let graphColumnWidth: CGFloat = min(144, CGFloat(laneCount) * laneSpacing + 14)
        let textColumnX = Metrics.margin + graphColumnWidth + 8
        let textColumnWidth = Metrics.contentWidth - graphColumnWidth - 8
        let tz = TimeZone(identifier: payload.timeZoneIdentifier) ?? .current

        var expectedIncomingCommitOIDs = Set<String>()

        for node in payload.graphNodes {
            let primaryAttr = makeGraphPrimaryLine(node: node, options: payload.options)
            let secondaryAttr = makeGraphSecondaryLine(node: node, timeZone: tz, options: payload.options)
            let primaryH = measureHeight(primaryAttr, width: textColumnWidth)
            let secondaryH = measureHeight(secondaryAttr, width: textColumnWidth)
            let rowHeight = max(28, primaryH + secondaryH + 10)

            canvas.ensureSpace(rowHeight) {
                drawSectionHeader("Branch Graph (continued)", canvas: canvas)
                drawGraphLegend(canvas: canvas)
            }

            let rowTopY = canvas.cursorY
            let rowBottomY = rowTopY - rowHeight
            let nodeCenterY = rowTopY - 12

            func laneX(_ lane: Int) -> CGFloat {
                Metrics.margin + 8 + CGFloat(lane) * laneSpacing
            }

            // 1. Passthrough rails
            for passthrough in node.activePassthroughLanes where passthrough.laneIndex != node.laneIndex {
                let x = laneX(passthrough.laneIndex)
                strokeLine(
                    from: CGPoint(x: x, y: rowTopY),
                    to: CGPoint(x: x, y: rowBottomY),
                    color: Palette.color(for: passthrough.paletteRole),
                    strokeStyle: passthrough.strokeStyle,
                    lineWidth: 1.4,
                    context: canvas.context
                )
            }

            // 2. Incoming vertical segment if an earlier row targeted this commit
            if expectedIncomingCommitOIDs.contains(node.commit.oid) {
                let x = laneX(node.laneIndex)
                strokeLine(
                    from: CGPoint(x: x, y: rowTopY),
                    to: CGPoint(x: x, y: nodeCenterY),
                    color: Palette.color(for: node.paletteRole),
                    strokeStyle: node.strokeStyle,
                    lineWidth: 1.5,
                    context: canvas.context
                )
            }

            // 3. Outgoing edges
            for edge in node.outgoingEdges {
                if let targetOID = edge.toCommitOID {
                    expectedIncomingCommitOIDs.insert(targetOID)
                }
                let start = CGPoint(x: laneX(edge.fromLane), y: nodeCenterY)
                let edgeColor = Palette.color(for: edge.paletteRole)
                let width: CGFloat = edge.isMergeSecondaryEdge ? 1.15 : 1.5

                if edge.continuation != nil {
                    let stubEnd = CGPoint(x: start.x, y: rowBottomY + 4)
                    strokeLine(from: start, to: stubEnd, color: edgeColor, strokeStyle: edge.strokeStyle, lineWidth: width, context: canvas.context)
                    strokeLine(
                        from: CGPoint(x: start.x - 3.5, y: stubEnd.y),
                        to: CGPoint(x: start.x + 3.5, y: stubEnd.y),
                        color: edgeColor,
                        strokeStyle: .solid,
                        lineWidth: 1.2,
                        context: canvas.context
                    )
                } else if edge.fromLane == edge.toLane {
                    strokeLine(
                        from: start,
                        to: CGPoint(x: start.x, y: rowBottomY),
                        color: edgeColor,
                        strokeStyle: edge.strokeStyle,
                        lineWidth: width,
                        context: canvas.context
                    )
                } else {
                    let end = CGPoint(x: laneX(edge.toLane), y: rowBottomY)
                    strokeCurve(
                        from: start,
                        to: end,
                        color: edgeColor,
                        strokeStyle: edge.strokeStyle,
                        lineWidth: width,
                        context: canvas.context
                    )
                }
            }

            // 4. Node glyph
            drawNodeGlyph(
                shape: node.glyphShape,
                center: CGPoint(x: laneX(node.laneIndex), y: nodeCenterY),
                fillColor: Palette.color(for: node.paletteRole),
                isHead: node.isHead,
                context: canvas.context
            )

            // 5. Commit text
            drawAttributed(
                primaryAttr,
                in: CGRect(x: textColumnX, y: rowTopY - 4 - primaryH - 2, width: textColumnWidth, height: primaryH + 4),
                context: canvas.context
            )
            drawAttributed(
                secondaryAttr,
                in: CGRect(x: textColumnX, y: rowTopY - 4 - primaryH - 2 - secondaryH - 2, width: textColumnWidth, height: secondaryH + 4),
                context: canvas.context
            )

            drawHorizontalLine(
                y: rowBottomY,
                xStart: textColumnX,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule.withAlphaComponent(0.55),
                lineWidth: 0.4,
                context: canvas.context
            )
            canvas.cursorY = rowBottomY
        }

        canvas.cursorY -= 14
    }

    private static func drawGraphLegend(canvas: PageCanvas) {
        let boxHeight: CGFloat = 28
        let rect = CGRect(
            x: Metrics.margin,
            y: canvas.cursorY - boxHeight,
            width: Metrics.contentWidth,
            height: boxHeight
        )
        fillAndStrokeRoundedRect(rect, radius: 4, fill: Palette.surfaceTint, stroke: Palette.rule, lineWidth: 0.6, context: canvas.context)

        let shapeItems: [(NodeGlyphShape, String)] = [
            (.circle, "Circle = Commit"),
            (.diamond, "Diamond = Merge"),
            (.hexagon, "Hexagon = HEAD"),
            (.roundedSquare, "Square = Boundary")
        ]

        var x = Metrics.margin + 10
        let topRowY = canvas.cursorY - 9
        for (shape, label) in shapeItems {
            drawNodeGlyph(
                shape: shape,
                center: CGPoint(x: x + 4, y: topRowY),
                fillColor: Palette.inkSecondary,
                isHead: shape == .hexagon,
                context: canvas.context,
                radius: 3.4
            )
            let attr = makeAttributed(label, font: .systemFont(ofSize: 7.5, weight: .medium), color: Palette.inkSecondary)
            drawAttributed(attr, in: CGRect(x: x + 11, y: topRowY - 6, width: 92, height: 12), context: canvas.context)
            x += 108
        }

        let strokeItems: [(EdgeStrokeStyle, String)] = [
            (.solid, "Solid"),
            (.dashed, "Dashed"),
            (.dashDot, "Dash-dot"),
            (.dotted, "Dotted")
        ]
        var sx = Metrics.margin + 10
        let bottomRowY = canvas.cursorY - 21
        for (style, label) in strokeItems {
            strokeLine(
                from: CGPoint(x: sx, y: bottomRowY),
                to: CGPoint(x: sx + 18, y: bottomRowY),
                color: Palette.inkPrimary,
                strokeStyle: style,
                lineWidth: 1.4,
                context: canvas.context
            )
            let attr = makeAttributed(label, font: .systemFont(ofSize: 7.5, weight: .medium), color: Palette.inkSecondary)
            drawAttributed(attr, in: CGRect(x: sx + 22, y: bottomRowY - 6, width: 70, height: 12), context: canvas.context)
            sx += 108
        }

        canvas.cursorY -= (boxHeight + 6)
    }

    private static func makeGraphPrimaryLine(
        node: GraphNodeLayout,
        options: ReportVisibilityOptions
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(makeAttributed(
            node.commit.shortOID,
            font: .monospacedSystemFont(ofSize: 8.5, weight: .bold),
            color: Palette.inkPrimary
        ))

        if !node.commit.refBadges.isEmpty {
            let refText = node.commit.refBadges.map { badge in
                switch badge.kind {
                case .tag: return "[tag: \(badge.name)]"
                case .head: return "[HEAD]"
                case .localBranch, .remoteTrackingBranch: return "[\(badge.name)]"
                }
            }.joined(separator: " ")
            result.append(makeAttributed(
                " \(refText)",
                font: .systemFont(ofSize: 8, weight: .semibold),
                color: Palette.barAdditions
            ))
        } else if node.isHead {
            result.append(makeAttributed(
                " [HEAD]",
                font: .systemFont(ofSize: 8, weight: .semibold),
                color: Palette.barAdditions
            ))
        }

        let subjectText = options.effectiveOmitCommitMessages
            ? (node.commit.isMerge ? "Merge \(node.commit.shortOID)" : "Commit \(node.commit.shortOID)")
            : node.commit.subject
        result.append(makeAttributed(
            "  \(subjectText)",
            font: .systemFont(ofSize: 9, weight: .medium),
            color: Palette.inkPrimary,
            lineBreakMode: .byCharWrapping
        ))
        return result
    }

    private static func makeGraphSecondaryLine(
        node: GraphNodeLayout,
        timeZone: TimeZone,
        options: ReportVisibilityOptions
    ) -> NSAttributedString {
        var parts: [String] = [formatTimestamp(node.commit.committerDate, timeZone: timeZone)]
        if !options.effectiveOmitAuthors, !node.commit.authorName.isEmpty {
            parts.append(node.commit.authorName)
        }
        let continuationLabels = node.outgoingEdges.compactMap { $0.continuation?.label }
        if !continuationLabels.isEmpty {
            parts.append(contentsOf: continuationLabels)
        } else if node.commit.isShallowBoundary {
            parts.append("Shallow history boundary")
        } else if node.commit.isTrueRoot {
            parts.append("Root commit")
        }

        return makeAttributed(
            parts.joined(separator: " • "),
            font: .systemFont(ofSize: 7.5, weight: .regular),
            color: Palette.inkMuted,
            lineBreakMode: .byWordWrapping
        )
    }

    // MARK: - Folder Activity Section

    private static func drawFolderActivitySection(payload: ImmutableReportPayload, canvas: PageCanvas) {
        let totalsText = "Total: \(payload.totalChangedLines) changed lines (+\(payload.totalAdditions) / -\(payload.totalDeletions))"
        let totalsAttr = makeAttributed(
            payload.options.effectiveOmitFilePaths ? "\(totalsText) • Folder names redacted" : totalsText,
            font: .systemFont(ofSize: 8.5, weight: .medium),
            color: Palette.inkSecondary
        )
        canvas.ensureSpace(payload.folderActivity.isEmpty ? 64 : 102)
        drawSectionHeader("Folder Activity", canvas: canvas)
        let totalsH = measureHeight(totalsAttr, width: Metrics.contentWidth)
        drawAttributed(
            totalsAttr,
            in: CGRect(x: Metrics.margin, y: canvas.cursorY - totalsH - 2, width: Metrics.contentWidth, height: totalsH + 4),
            context: canvas.context
        )
        canvas.cursorY -= (totalsH + 8)

        if payload.folderActivity.isEmpty {
            let emptyAttr = makeAttributed(
                "No non-merge folder activity recorded in the selected period.",
                font: .systemFont(ofSize: 9, weight: .regular),
                color: Palette.inkSecondary
            )
            let h = measureHeight(emptyAttr, width: Metrics.contentWidth)
            drawAttributed(
                emptyAttr,
                in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4),
                context: canvas.context
            )
            canvas.cursorY -= (h + 14)
            return
        }

        drawFolderTableHeader(canvas: canvas)
        let maxLines = max(1, payload.folderActivity.map(\.totalChangedLines).max() ?? 1)

        for stat in payload.folderActivity {
            let nameAttr = makeAttributed(
                stat.folderName,
                font: .systemFont(ofSize: 8.5, weight: .medium),
                color: Palette.inkPrimary,
                lineBreakMode: .byCharWrapping
            )
            let nameH = measureHeight(nameAttr, width: 140)
            let rowH = max(20, nameH + 8)

            canvas.ensureSpace(rowH) {
                drawSectionHeader("Folder Activity (continued)", canvas: canvas)
                drawFolderTableHeader(canvas: canvas)
            }

            let rowTop = canvas.cursorY
            let rowBottom = rowTop - rowH

            drawAttributed(
                nameAttr,
                in: CGRect(x: Metrics.margin + 6, y: rowTop - 4 - nameH - 2, width: 140, height: nameH + 4),
                context: canvas.context
            )

            // Proportional bar
            let barX = Metrics.margin + 154
            let barW: CGFloat = 140
            let barH: CGFloat = 8
            let barY = rowTop - 13
            fillRoundedRect(CGRect(x: barX, y: barY, width: barW, height: barH), radius: 2, color: Palette.barTrack, context: canvas.context)

            let addW = barW * CGFloat(stat.additions) / CGFloat(maxLines)
            let delW = barW * CGFloat(stat.deletions) / CGFloat(maxLines)
            if addW > 0.5 {
                fillRect(CGRect(x: barX, y: barY, width: addW, height: barH), color: Palette.barAdditions, context: canvas.context)
            }
            if delW > 0.5 {
                fillRect(CGRect(x: barX + addW, y: barY, width: min(delW, barW - addW), height: barH), color: Palette.barDeletions, context: canvas.context)
            }

            let filesText = stat.binaryFilesCount > 0
                ? "\(stat.touchedFilesCount) (\(stat.binaryFilesCount) bin)"
                : "\(stat.touchedFilesCount)"
            drawRightAlignedCell(filesText, x: Metrics.margin + 302, y: rowTop - 16, width: 52, color: Palette.inkSecondary, context: canvas.context)
            drawRightAlignedCell("+\(stat.additions)", x: Metrics.margin + 358, y: rowTop - 16, width: 50, color: Palette.barAdditions, context: canvas.context)
            drawRightAlignedCell("-\(stat.deletions)", x: Metrics.margin + 412, y: rowTop - 16, width: 50, color: Palette.inkSecondary, context: canvas.context)
            drawRightAlignedCell("\(stat.totalChangedLines)", x: Metrics.margin + 466, y: rowTop - 16, width: 44, weight: .semibold, color: Palette.inkPrimary, context: canvas.context)

            drawHorizontalLine(
                y: rowBottom,
                xStart: Metrics.margin,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule.withAlphaComponent(0.6),
                lineWidth: 0.4,
                context: canvas.context
            )
            canvas.cursorY = rowBottom
        }
        canvas.cursorY -= 14
    }

    private static func drawFolderTableHeader(canvas: PageCanvas) {
        let headerH: CGFloat = 18
        let rect = CGRect(x: Metrics.margin, y: canvas.cursorY - headerH, width: Metrics.contentWidth, height: headerH)
        fillRect(rect, color: Palette.surfaceTint, context: canvas.context)
        drawHorizontalLine(y: canvas.cursorY - headerH, xStart: Metrics.margin, xEnd: Metrics.margin + Metrics.contentWidth, color: Palette.rule, lineWidth: 0.6, context: canvas.context)

        let y = canvas.cursorY - 14
        drawAttributed(makeAttributed("Folder", font: .systemFont(ofSize: 7.5, weight: .bold), color: Palette.inkSecondary), in: CGRect(x: Metrics.margin + 6, y: y, width: 140, height: 12), context: canvas.context)
        drawAttributed(makeAttributed("Distribution", font: .systemFont(ofSize: 7.5, weight: .bold), color: Palette.inkSecondary), in: CGRect(x: Metrics.margin + 154, y: y, width: 140, height: 12), context: canvas.context)
        drawRightAlignedCell("Files", x: Metrics.margin + 302, y: y, width: 52, weight: .bold, color: Palette.inkSecondary, context: canvas.context)
        drawRightAlignedCell("Added", x: Metrics.margin + 358, y: y, width: 50, weight: .bold, color: Palette.inkSecondary, context: canvas.context)
        drawRightAlignedCell("Deleted", x: Metrics.margin + 412, y: y, width: 50, weight: .bold, color: Palette.inkSecondary, context: canvas.context)
        drawRightAlignedCell("Total", x: Metrics.margin + 466, y: y, width: 44, weight: .bold, color: Palette.inkSecondary, context: canvas.context)

        canvas.cursorY -= headerH
    }

    // MARK: - Selected Commit & Changed Files Section

    private static func drawSelectedCommitSection(payload: ImmutableReportPayload, canvas: PageCanvas) {
        guard let commit = payload.selectedCommit else {
            canvas.ensureSpace(54)
            drawSectionHeader("Selected Commit & Changed Files", canvas: canvas)
            let emptyAttr = makeAttributed(
                "No commit selected for detailed file inspection.",
                font: .systemFont(ofSize: 9, weight: .regular),
                color: Palette.inkSecondary
            )
            let h = measureHeight(emptyAttr, width: Metrics.contentWidth)
            drawAttributed(emptyAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4), context: canvas.context)
            canvas.cursorY -= (h + 14)
            return
        }

        let tz = TimeZone(identifier: payload.timeZoneIdentifier) ?? .current
        var metaLines: [String] = []
        metaLines.append("\(commit.shortOID) (\(commit.oid))")
        if !payload.options.effectiveOmitAuthors, !commit.authorName.isEmpty {
            let emailPart = commit.authorEmail.isEmpty ? "" : " <\(commit.authorEmail)>"
            metaLines.append("Author: \(commit.authorName)\(emailPart)")
        }
        metaLines.append("Committed: \(formatTimestamp(commit.committerDate, timeZone: tz))")
        if let diff = payload.selectedCommitDiff {
            metaLines.append("Comparison: \(diff.comparison.descriptionLabel)")
        }

        let subjectText = payload.options.effectiveOmitCommitMessages
            ? (commit.isMerge ? "Merge \(commit.shortOID)" : "Commit \(commit.shortOID)")
            : commit.subject
        let subjectAttr = makeAttributed(
            subjectText,
            font: .systemFont(ofSize: 10.5, weight: .semibold),
            color: Palette.inkPrimary,
            lineBreakMode: .byCharWrapping
        )
        let metaAttr = makeAttributed(
            metaLines.joined(separator: "\n"),
            font: .systemFont(ofSize: 8, weight: .regular),
            color: Palette.inkSecondary,
            lineBreakMode: .byCharWrapping
        )
        let bodyAttr: NSAttributedString? = (!payload.options.effectiveOmitCommitMessages && !commit.body.isEmpty)
            ? makeAttributed(commit.body, font: .systemFont(ofSize: 8.5, weight: .regular), color: Palette.inkPrimary, lineBreakMode: .byWordWrapping)
            : nil

        let subjectH = measureHeight(subjectAttr, width: Metrics.contentWidth - 20)
        let metaH = measureHeight(metaAttr, width: Metrics.contentWidth - 20)
        let bodyH = bodyAttr.map { measureHeight($0, width: Metrics.contentWidth - 20) + 6 } ?? 0
        let cardH = 14 + subjectH + 4 + metaH + bodyH

        canvas.ensureSpace(28 + cardH + 10)
        drawSectionHeader("Selected Commit & Changed Files", canvas: canvas)
        let cardRect = CGRect(x: Metrics.margin, y: canvas.cursorY - cardH, width: Metrics.contentWidth, height: cardH)
        fillAndStrokeRoundedRect(cardRect, radius: 4, fill: Palette.surfaceTint, stroke: Palette.rule, lineWidth: 0.75, context: canvas.context)

        var y = canvas.cursorY - 7
        drawAttributed(subjectAttr, in: CGRect(x: Metrics.margin + 10, y: y - subjectH - 2, width: Metrics.contentWidth - 20, height: subjectH + 4), context: canvas.context)
        y -= (subjectH + 4)
        drawAttributed(metaAttr, in: CGRect(x: Metrics.margin + 10, y: y - metaH - 2, width: Metrics.contentWidth - 20, height: metaH + 4), context: canvas.context)
        y -= (metaH + 4)
        if let bodyAttr {
            let h = measureHeight(bodyAttr, width: Metrics.contentWidth - 20)
            drawAttributed(bodyAttr, in: CGRect(x: Metrics.margin + 10, y: y - h - 2, width: Metrics.contentWidth - 20, height: h + 4), context: canvas.context)
        }
        canvas.cursorY -= (cardH + 8)

        guard let diff = payload.selectedCommitDiff else {
            return
        }

        if payload.options.effectiveOmitFilePaths {
            let binarySuffix = diff.binaryFilesCount > 0 ? ", \(diff.binaryFilesCount) binary" : ""
            let summaryAttr = makeAttributed(
                "Changed file paths omitted for privacy. Diff totals: +\(diff.totalAdditions) / -\(diff.totalDeletions)\(binarySuffix).",
                font: .systemFont(ofSize: 8.5, weight: .regular),
                color: Palette.inkSecondary
            )
            let h = measureHeight(summaryAttr, width: Metrics.contentWidth)
            canvas.ensureSpace(h + 12)
            drawAttributed(summaryAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4), context: canvas.context)
            canvas.cursorY -= (h + 14)
            return
        }

        let summaryLine = makeAttributed(
            "Changed Files (\(diff.files.count) files, +\(diff.totalAdditions) / -\(diff.totalDeletions))",
            font: .systemFont(ofSize: 9, weight: .semibold),
            color: Palette.inkPrimary
        )
        let summaryH = measureHeight(summaryLine, width: Metrics.contentWidth)
        canvas.ensureSpace(summaryH + 20)
        drawAttributed(summaryLine, in: CGRect(x: Metrics.margin, y: canvas.cursorY - summaryH - 2, width: Metrics.contentWidth, height: summaryH + 4), context: canvas.context)
        canvas.cursorY -= (summaryH + 6)

        if diff.files.isEmpty {
            let noneAttr = makeAttributed("No changed files in this commit.", font: .systemFont(ofSize: 8.5, weight: .regular), color: Palette.inkSecondary)
            let h = measureHeight(noneAttr, width: Metrics.contentWidth)
            drawAttributed(noneAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4), context: canvas.context)
            canvas.cursorY -= (h + 12)
            return
        }

        let pathWidth = Metrics.contentWidth - 110
        for file in diff.files {
            let badge = shortCode(for: file.changeKind)
            let displayPath = file.previousPath.map { "\($0) → \(file.path)" } ?? file.path
            let pathAttr = makeAttributed(
                "[\(badge)] \(displayPath)",
                font: .monospacedSystemFont(ofSize: 8, weight: .regular),
                color: Palette.inkPrimary,
                lineBreakMode: .byCharWrapping
            )
            let statText = file.isBinary ? "Binary" : "+\(file.additions ?? 0) / -\(file.deletions ?? 0)"
            let statAttr = makeAttributed(
                statText,
                font: .monospacedSystemFont(ofSize: 8, weight: .medium),
                color: Palette.inkSecondary,
                alignment: .right
            )

            let pathH = measureHeight(pathAttr, width: pathWidth)
            let rowH = max(18, pathH + 6)

            canvas.ensureSpace(rowH) {
                drawSectionHeader("Selected Commit Files (continued)", canvas: canvas)
            }

            let rowTop = canvas.cursorY
            drawAttributed(
                pathAttr,
                in: CGRect(x: Metrics.margin + 4, y: rowTop - 3 - pathH - 2, width: pathWidth, height: pathH + 4),
                context: canvas.context
            )
            drawAttributed(
                statAttr,
                in: CGRect(x: Metrics.margin + pathWidth + 10, y: rowTop - 16, width: 96, height: 14),
                context: canvas.context
            )
            drawHorizontalLine(
                y: rowTop - rowH,
                xStart: Metrics.margin,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule.withAlphaComponent(0.5),
                lineWidth: 0.4,
                context: canvas.context
            )
            canvas.cursorY = rowTop - rowH
        }
        canvas.cursorY -= 14
    }

    // MARK: - Working Tree Status Section

    private static func drawWorkingTreeSection(payload: ImmutableReportPayload, canvas: PageCanvas) {
        let tz = TimeZone(identifier: payload.timeZoneIdentifier) ?? .current
        let observedText = "Observed at \(formatTimestamp(payload.workingTree.observedAt, timeZone: tz))"

        canvas.ensureSpace(56)
        drawSectionHeader("Working Tree Status", canvas: canvas)

        let observedAttr = makeAttributed(observedText, font: .systemFont(ofSize: 8, weight: .regular), color: Palette.inkMuted)
        let observedH = measureHeight(observedAttr, width: Metrics.contentWidth)
        drawAttributed(observedAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - observedH - 2, width: Metrics.contentWidth, height: observedH + 4), context: canvas.context)
        canvas.cursorY -= (observedH + 6)

        if payload.options.effectiveOmitFilePaths {
            let text: String
            if payload.pendingPathsCount == 0 {
                text = "Working tree is clean at capture time."
            } else {
                text = "\(payload.pendingPathsCount) pending path\(payload.pendingPathsCount == 1 ? "" : "s") at capture time (+\(payload.workingTree.totalAdditions) / -\(payload.workingTree.totalDeletions)). File paths omitted for privacy."
            }
            let attr = makeAttributed(text, font: .systemFont(ofSize: 9, weight: .regular), color: Palette.inkPrimary, lineBreakMode: .byWordWrapping)
            let h = measureHeight(attr, width: Metrics.contentWidth)
            canvas.ensureSpace(h + 10)
            drawAttributed(attr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4), context: canvas.context)
            canvas.cursorY -= (h + 12)
            return
        }

        if payload.workingTree.isClean {
            let cleanAttr = makeAttributed(
                "Working tree is clean at capture time (0 pending paths).",
                font: .systemFont(ofSize: 9, weight: .regular),
                color: Palette.inkSecondary
            )
            let h = measureHeight(cleanAttr, width: Metrics.contentWidth)
            drawAttributed(cleanAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4), context: canvas.context)
            canvas.cursorY -= (h + 12)
            return
        }

        let wtSummary = "Pending paths: \(payload.workingTree.pendingPathsCount) (Staged: \(payload.workingTree.stagedCount), Unstaged: \(payload.workingTree.unstagedCount), Untracked: \(payload.workingTree.untrackedCount), Conflicted: \(payload.workingTree.conflictedCount)) • +\(payload.workingTree.totalAdditions) / -\(payload.workingTree.totalDeletions)"
        let wtSummaryAttr = makeAttributed(wtSummary, font: .systemFont(ofSize: 8.5, weight: .medium), color: Palette.inkPrimary)
        let wtSummaryH = measureHeight(wtSummaryAttr, width: Metrics.contentWidth)
        canvas.ensureSpace(wtSummaryH + 14)
        drawAttributed(wtSummaryAttr, in: CGRect(x: Metrics.margin, y: canvas.cursorY - wtSummaryH - 2, width: Metrics.contentWidth, height: wtSummaryH + 4), context: canvas.context)
        canvas.cursorY -= (wtSummaryH + 6)

        let pathWidth = Metrics.contentWidth - 150
        for entry in payload.workingTree.entries {
            var states: [String] = []
            if entry.isConflicted { states.append("Conflicted") }
            if entry.isStaged { states.append("Staged") }
            if entry.isUnstaged { states.append("Unstaged") }
            if entry.isUntracked { states.append("Untracked") }
            let stateBadge = states.joined(separator: "/")

            let displayPath = entry.originalPath.map { "\($0) → \(entry.path)" } ?? entry.path
            let pathAttr = makeAttributed(
                "[\(stateBadge)] \(displayPath)",
                font: .monospacedSystemFont(ofSize: 8, weight: .regular),
                color: Palette.inkPrimary,
                lineBreakMode: .byCharWrapping
            )
            let statText: String
            if entry.isBinary {
                statText = "Binary"
            } else if entry.additions != nil || entry.deletions != nil {
                statText = "+\(entry.additions ?? 0) / -\(entry.deletions ?? 0)"
            } else {
                statText = "—"
            }
            let statAttr = makeAttributed(
                statText,
                font: .monospacedSystemFont(ofSize: 8, weight: .medium),
                color: Palette.inkSecondary,
                alignment: .right
            )

            let pathH = measureHeight(pathAttr, width: pathWidth)
            let rowH = max(18, pathH + 6)
            canvas.ensureSpace(rowH) {
                drawSectionHeader("Working Tree Status (continued)", canvas: canvas)
            }

            let rowTop = canvas.cursorY
            drawAttributed(
                pathAttr,
                in: CGRect(x: Metrics.margin + 4, y: rowTop - 3 - pathH - 2, width: pathWidth, height: pathH + 4),
                context: canvas.context
            )
            drawAttributed(
                statAttr,
                in: CGRect(x: Metrics.margin + pathWidth + 10, y: rowTop - 16, width: 136, height: 14),
                context: canvas.context
            )
            drawHorizontalLine(
                y: rowTop - rowH,
                xStart: Metrics.margin,
                xEnd: Metrics.margin + Metrics.contentWidth,
                color: Palette.rule.withAlphaComponent(0.5),
                lineWidth: 0.4,
                context: canvas.context
            )
            canvas.cursorY = rowTop - rowH
        }
        canvas.cursorY -= 12
    }

    // MARK: - Drawing Primitives

    private static func drawSectionHeader(_ title: String, canvas: PageCanvas) {
        let titleAttr = makeAttributed(
            title,
            font: .systemFont(ofSize: 12, weight: .bold),
            color: Palette.inkPrimary
        )
        let h = measureHeight(titleAttr, width: Metrics.contentWidth)
        drawAttributed(
            titleAttr,
            in: CGRect(x: Metrics.margin, y: canvas.cursorY - h - 2, width: Metrics.contentWidth, height: h + 4),
            context: canvas.context
        )
        let ruleY = canvas.cursorY - h - 4
        drawHorizontalLine(
            y: ruleY,
            xStart: Metrics.margin,
            xEnd: Metrics.margin + Metrics.contentWidth,
            color: Palette.bannerFill,
            lineWidth: 1.0,
            context: canvas.context
        )
        canvas.cursorY = ruleY - 8
    }

    private static func drawRightAlignedCell(
        _ text: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor,
        context: CGContext?
    ) {
        let attr = makeAttributed(
            text,
            font: .monospacedSystemFont(ofSize: 8, weight: weight),
            color: color,
            alignment: .right
        )
        drawAttributed(attr, in: CGRect(x: x, y: y, width: width, height: 14), context: context)
    }

    private static func drawNodeGlyph(
        shape: NodeGlyphShape,
        center: CGPoint,
        fillColor: NSColor,
        isHead: Bool,
        context: CGContext?,
        radius: CGFloat = 4.5
    ) {
        guard let context else { return }
        context.saveGState()

        let path = CGMutablePath()
        switch shape {
        case .circle:
            path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        case .diamond:
            let r = radius * 1.15
            path.move(to: CGPoint(x: center.x, y: center.y + r))
            path.addLine(to: CGPoint(x: center.x + r, y: center.y))
            path.addLine(to: CGPoint(x: center.x, y: center.y - r))
            path.addLine(to: CGPoint(x: center.x - r, y: center.y))
            path.closeSubpath()
        case .roundedSquare:
            let r = radius * 0.95
            path.addRoundedRect(
                in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2),
                cornerWidth: 1.8,
                cornerHeight: 1.8
            )
        case .hexagon:
            let r = radius * 1.15
            for i in 0..<6 {
                let angle = CGFloat(i) * (.pi / 3) - (.pi / 6)
                let pt = CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            path.closeSubpath()
        }

        // White halo ensures clean separation from intersecting branch rails in print/grayscale.
        context.addPath(path)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(2.6)
        context.strokePath()

        context.addPath(path)
        context.setFillColor(fillColor.cgColor)
        context.fillPath()

        if isHead {
            context.addPath(path)
            context.setStrokeColor(Palette.inkPrimary.cgColor)
            context.setLineWidth(1.1)
            context.strokePath()
        }

        context.restoreGState()
    }

    private static func strokeLine(
        from start: CGPoint,
        to end: CGPoint,
        color: NSColor,
        strokeStyle: EdgeStrokeStyle,
        lineWidth: CGFloat,
        context: CGContext?
    ) {
        guard let context else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        applyDash(strokeStyle, to: context)
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.restoreGState()
    }

    private static func strokeCurve(
        from start: CGPoint,
        to end: CGPoint,
        color: NSColor,
        strokeStyle: EdgeStrokeStyle,
        lineWidth: CGFloat,
        context: CGContext?
    ) {
        guard let context else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        applyDash(strokeStyle, to: context)
        let midY = (start.y + end.y) * 0.5
        context.move(to: start)
        context.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: midY),
            control2: CGPoint(x: end.x, y: midY)
        )
        context.strokePath()
        context.restoreGState()
    }

    private static func applyDash(_ style: EdgeStrokeStyle, to context: CGContext) {
        switch style {
        case .solid:
            context.setLineDash(phase: 0, lengths: [])
        case .dashed:
            context.setLineDash(phase: 0, lengths: [5, 3])
        case .dashDot:
            context.setLineDash(phase: 0, lengths: [6, 2.5, 1.5, 2.5])
        case .dotted:
            context.setLineDash(phase: 0, lengths: [1.4, 2.6])
        }
    }

    private static func drawHorizontalLine(
        y: CGFloat,
        xStart: CGFloat,
        xEnd: CGFloat,
        color: NSColor,
        lineWidth: CGFloat,
        context: CGContext?
    ) {
        guard let context else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.move(to: CGPoint(x: xStart, y: y))
        context.addLine(to: CGPoint(x: xEnd, y: y))
        context.strokePath()
        context.restoreGState()
    }

    private static func fillRect(_ rect: CGRect, color: NSColor, context: CGContext?) {
        guard let context else { return }
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.fill(rect)
        context.restoreGState()
    }

    private static func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: NSColor, context: CGContext?) {
        guard let context else { return }
        context.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.restoreGState()
    }

    private static func fillAndStrokeRoundedRect(
        _ rect: CGRect,
        radius: CGFloat,
        fill: NSColor,
        stroke: NSColor,
        lineWidth: CGFloat,
        context: CGContext?
    ) {
        guard let context else { return }
        context.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.setFillColor(fill.cgColor)
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(stroke.cgColor)
        context.setLineWidth(lineWidth)
        context.strokePath()
        context.restoreGState()
    }

    // MARK: - CoreText Helpers

    private static func makeAttributed(
        _ text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byWordWrapping,
        lineSpacing: CGFloat = 1.5
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = lineBreakMode
        paragraph.lineSpacing = lineSpacing
        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }

    private static func makeKeyValueAttributed(label: String, value: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(makeAttributed(
            "\(label): ",
            font: .systemFont(ofSize: 8.5, weight: .semibold),
            color: Palette.inkSecondary
        ))
        result.append(makeAttributed(
            value,
            font: .systemFont(ofSize: 8.5, weight: .regular),
            color: Palette.inkPrimary,
            lineBreakMode: .byCharWrapping
        ))
        return result
    }

    private static func measureHeight(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
            nil
        )
        return ceil(size.height)
    }

    private static func drawAttributed(_ attr: NSAttributedString, in rect: CGRect, context: CGContext?) {
        guard let context, rect.width > 0, rect.height > 0 else { return }
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }

    private static func formatTimestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }

    private static func shortCode(for kind: FileChangeKind) -> String {
        switch kind {
        case .added: return "A"
        case .modified: return "M"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .typeChanged: return "T"
        case .unmerged: return "U"
        }
    }
}
