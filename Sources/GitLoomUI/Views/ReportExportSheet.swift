import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import GitLoomCore

struct ReportExportPresentation: View {
    let store: WorkspaceStore
    @State private var draft: ExportSheetState

    init(store: WorkspaceStore, draft: ExportSheetState) {
        self.store = store
        self._draft = State(initialValue: draft)
    }

    var body: some View {
        // SwiftUI can still lay out the sheet after its presentation item has been cleared.
        ReportExportSheet(store: store, draft: $draft)
    }
}

/// Modal export preview sheet operating exclusively against the frozen snapshot
/// captured when `openExportSheet()` was invoked (`GL-07`).
public struct ReportExportSheet: View {
    private enum PresetChoice: Hashable {
        case builtIn(BuiltInReportPreset)
        case saved(UUID)
        case custom
    }

    private struct RenderedPreview {
        let options: ReportVisibilityOptions
        let data: Data
    }

    @Bindable var store: WorkspaceStore
    @Binding var draft: ExportSheetState

    @State private var renderedPreview: RenderedPreview?
    @State private var renderError: String?
    @State private var exportError: String?
    @State private var isChoosingDestination = false
    @State private var savedPresets: [SavedReportPreset] = []
    @State private var selectedPreset = PresetChoice.builtIn(.full)
    @State private var newPresetName = ""
    @State private var showsSavePreset = false
    @State private var presetError: String?

    private let presetStore = ReportPresetStore()

    public init(store: WorkspaceStore, draft: Binding<ExportSheetState>) {
        self.store = store
        self._draft = draft
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar

            Divider()
                .overlay(GitLoomTheme.elevatedBorder)

            HStack(spacing: 0) {
                controlsColumn
                    .frame(width: 330)
                    .background(GitLoomTheme.surfaceCard)

                Divider()
                    .overlay(GitLoomTheme.elevatedBorder)

                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(GitLoomTheme.canvas)
            }
        }
        .frame(minWidth: 700, idealWidth: 940, minHeight: 500, idealHeight: 640)
        .background(GitLoomTheme.canvas)
        .disabled(isChoosingDestination)
        .interactiveDismissDisabled(isChoosingDestination)
        .onAppear {
            savedPresets = presetStore.load()
            syncPresetSelection()
            regeneratePreview()
        }
        .onChange(of: draft.options) { _, _ in
            syncPresetSelection()
            regeneratePreview()
        }
        .alert("Save Report Preset", isPresented: $showsSavePreset) {
            TextField("Preset name", text: $newPresetName)
            Button("Cancel", role: .cancel) { }
            Button("Save") { savePreset() }
        } message: {
            Text("Save these section and privacy settings on this Mac.")
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Export PDF Report")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.primaryInk)

                HStack(spacing: 8) {
                    Label(
                        "Frozen snapshot: \(Self.timestampFormatter.string(from: draft.frozenSnapshot.capturedAt))",
                        systemImage: "snowflake"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.mint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(GitLoomTheme.mint.opacity(0.14)))

                    Text("\(draft.frozenSnapshot.commitsInRangeCount) commits · \(draft.frozenSnapshot.period.formattedRangeLabel)")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
            }

            Spacer()

            Button("Cancel") {
                store.closeExportSheet()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                savePDF()
            } label: {
                Label("Save PDF…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .tint(GitLoomTheme.lime)
            .foregroundStyle(GitLoomTheme.limeInk)
            .disabled(renderedPreview?.options != draft.options)
        }
        .padding(14)
        .background(GitLoomTheme.surfaceCard)
    }

    private var controlsColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                presetControls

                Divider()
                    .overlay(GitLoomTheme.elevatedBorder)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Included Sections")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.primaryInk)

                    Toggle("Summary & Repository Pulse", isOn: $draft.options.includeSummarySection)
                    Toggle("Branch Graph", isOn: sectionBinding(\.includeBranchGraphSection))
                        .disabled(draft.options.externalSummaryPrivacyMode)
                    Toggle("Folder Activity", isOn: $draft.options.includeFolderActivitySection)
                    Toggle("Selected Commit & Files", isOn: sectionBinding(\.includeSelectedCommitSection))
                        .disabled(draft.options.externalSummaryPrivacyMode)
                    Toggle("Working Tree Status", isOn: $draft.options.includeWorkingTreeSection)
                }

                Divider()
                    .overlay(GitLoomTheme.elevatedBorder)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Privacy Controls")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.primaryInk)

                    if draft.options.externalSummaryPrivacyMode {
                        Label(
                            "Aggregate activity only. Repository and ref names, commit IDs, authors, messages, and paths are hidden.",
                            systemImage: "lock.shield"
                        )
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                    } else {
                        Toggle(
                            "Summary-only mode (omit authors, file paths, and commit messages)",
                            isOn: $draft.options.summaryOnlyPrivacyMode
                        )
                        .tint(GitLoomTheme.mint)

                        Toggle("Omit repository name", isOn: $draft.options.omitRepositoryName)
                        Group {
                            Toggle("Omit author names", isOn: summaryPrivacyBinding(\.omitAuthorNames))
                            Toggle("Omit file paths", isOn: summaryPrivacyBinding(\.omitFilePaths))
                            Toggle("Omit commit messages", isOn: summaryPrivacyBinding(\.omitCommitMessages))
                        }
                        .disabled(draft.options.summaryOnlyPrivacyMode)
                    }
                }

                if let exportError {
                    Label(exportError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.coral)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(GitLoomTheme.coral.opacity(0.12))
                        )
                }

                if let renderError {
                    Label(renderError, systemImage: "exclamationmark.octagon")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.coral)
                }
            }
            .toggleStyle(.checkbox)
            .foregroundStyle(GitLoomTheme.primaryInk)
            .padding(16)
        }
    }

    private var presetControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Report Preset", selection: Binding(get: { selectedPreset }, set: applyPreset)) {
                ForEach(BuiltInReportPreset.allCases, id: \.self) { preset in
                    Text(preset.rawValue).tag(PresetChoice.builtIn(preset))
                }
                ForEach(savedPresets) { preset in
                    Text(preset.name).tag(PresetChoice.saved(preset.id))
                }
                if selectedPreset == .custom {
                    Text("Custom").tag(PresetChoice.custom)
                }
            }

            HStack(spacing: 8) {
                Button("Save as Preset…") {
                    newPresetName = ""
                    presetError = nil
                    showsSavePreset = true
                }
                if case .saved(let id) = selectedPreset {
                    Button("Delete Preset", role: .destructive) { deletePreset(id: id) }
                }
            }
            .controlSize(.small)

            if let presetError {
                Text(presetError)
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.coral)
            }
        }
    }

    private func sectionBinding(_ setting: WritableKeyPath<ReportVisibilityOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { !draft.options.externalSummaryPrivacyMode && draft.options[keyPath: setting] },
            set: { draft.options[keyPath: setting] = $0 }
        )
    }

    private func summaryPrivacyBinding(_ setting: WritableKeyPath<ReportVisibilityOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { draft.options.summaryOnlyPrivacyMode || draft.options[keyPath: setting] },
            set: { draft.options[keyPath: setting] = $0 }
        )
    }

    private func options(for preset: PresetChoice) -> ReportVisibilityOptions? {
        switch preset {
        case .builtIn(let preset): preset.options
        case .saved(let id): savedPresets.first(where: { $0.id == id })?.options
        case .custom: nil
        }
    }

    private func applyPreset(_ choice: PresetChoice) {
        guard let options = options(for: choice) else { return }
        selectedPreset = choice
        draft.options = options
        presetError = nil
        exportError = nil
    }

    private func syncPresetSelection() {
        if options(for: selectedPreset) == draft.options { return }
        if let preset = BuiltInReportPreset.allCases.first(where: { $0.options == draft.options }) {
            selectedPreset = .builtIn(preset)
        } else if let preset = savedPresets.first(where: { $0.options == draft.options }) {
            selectedPreset = .saved(preset.id)
        } else {
            selectedPreset = .custom
        }
    }

    private func savePreset() {
        do {
            let preset = try presetStore.save(name: newPresetName, options: draft.options)
            savedPresets = presetStore.load()
            selectedPreset = .saved(preset.id)
        } catch {
            presetError = error.localizedDescription
        }
    }

    private func deletePreset(id: UUID) {
        do {
            try presetStore.remove(id: id)
            savedPresets = presetStore.load()
            syncPresetSelection()
            presetError = nil
        } catch {
            presetError = error.localizedDescription
        }
    }

    @ViewBuilder
    private var previewPane: some View {
        if store.reportService != nil {
            if let renderedPreview, renderedPreview.options == draft.options {
                PDFPreviewRepresentable(data: renderedPreview.data)
            } else if let renderError {
                ContentUnavailableView("Preview Unavailable", systemImage: "doc.badge.exclamationmark", description: Text(renderError))
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Rendering PDF preview…")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Label("PDF renderer unavailable in preview mode", systemImage: "doc.text")
                        .font(.headline)
                        .foregroundStyle(GitLoomTheme.amber)

                    Text("Frozen snapshot details:")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.primaryInk)

                    Group {
                        Text("Repository: \(draft.options.effectiveOmitRepositoryName ? "Redacted" : draft.frozenSnapshot.repository.displayName)")
                        Text("Period: \(draft.frozenSnapshot.period.formattedRangeLabel)")
                        Text("Commits in range: \(draft.frozenSnapshot.commitsInRangeCount)")
                        Text("Local branch tips in range: \(draft.frozenSnapshot.localBranchTipsInRangeCount)")
                        Text("Pending paths: \(draft.frozenSnapshot.workingTree.pendingPathsCount)")
                        if draft.options.externalSummaryPrivacyMode {
                            Text("Privacy: External Summary")
                        } else if draft.options.summaryOnlyPrivacyMode {
                            Text("Privacy: Summary Only")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        }
    }

    private func regeneratePreview() {
        renderError = nil
        do {
            let capturedDraft = draft
            let data = try store.renderExportPDFData(for: capturedDraft)
            renderedPreview = data.map { RenderedPreview(options: capturedDraft.options, data: $0) }
        } catch {
            renderedPreview = nil
            renderError = error.localizedDescription
        }
    }

    private func savePDF() {
        guard !isChoosingDestination,
              store.reportService != nil,
              let renderedPreview,
              renderedPreview.options == draft.options else { return }

        let draftID = draft.id
        exportError = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        let baseName = draft.options.effectiveOmitRepositoryName
            ? "gitloom-summary-report"
            : "\(draft.frozenSnapshot.repository.displayName)-gitloom-report"
        panel.nameFieldStringValue = "\(baseName).pdf"

        isChoosingDestination = true
        Task { @MainActor in
            defer { isChoosingDestination = false }
            let response = await panel.begin()
            guard response == .OK, let destinationURL = panel.url else { return }
            do {
                try store.saveExportPDF(renderedPreview.data, draftID: draftID, to: destinationURL)
            } catch {
                exportError = "Could not save PDF: \(error.localizedDescription)"
            }
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()
}

private struct PDFPreviewRepresentable: NSViewRepresentable {
    let data: Data

    final class Coordinator {
        var lastData: Data?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = NSColor(GitLoomTheme.canvas)
        pdfView.document = PDFDocument(data: data)
        context.coordinator.lastData = data
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if context.coordinator.lastData != data {
            pdfView.document = PDFDocument(data: data)
            context.coordinator.lastData = data
        }
    }
}
