import Foundation

/// Default `ReportPDFProviding` implementation composing `ReportModelBuilder`,
/// `PDFReportRenderer`, and `ReportExporter`.
public struct PDFReportService: ReportPDFProviding, Sendable {
    public init() {}

    public func buildPayload(
        from snapshot: RepositorySnapshot,
        graphNodes: [GraphNodeLayout],
        selectedCommitOID: String?,
        options: ReportVisibilityOptions
    ) -> ImmutableReportPayload {
        ReportModelBuilder.build(
            from: snapshot,
            graphNodes: graphNodes,
            selectedCommitOID: selectedCommitOID,
            options: options
        )
    }

    public func renderPDF(from payload: ImmutableReportPayload) throws -> Data {
        try PDFReportRenderer.render(payload: payload)
    }

    public func exportPDF(_ data: Data, to destinationURL: URL) throws {
        try ReportExporter.writePDF(data, to: destinationURL)
    }
}
