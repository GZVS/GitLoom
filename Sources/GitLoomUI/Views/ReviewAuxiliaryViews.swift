import AppKit
import GitLoomCore
import SwiftUI
import UniformTypeIdentifiers

struct WorktreeOverviewView: View {
    let review: ReviewStore
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Local Worktrees")
                        .font(.title2.bold())
                    Text("Pending paths and locally known upstream status for each checkout.")
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
                Spacer()
                if review.isLoadingWorktrees {
                    ProgressView().controlSize(.small).accessibilityLabel("Reading worktrees")
                }
                Button("Refresh", systemImage: "arrow.clockwise") { refresh &+= 1 }
                    .disabled(review.isLoadingWorktrees)
            }
            .padding(16)
            Divider()

            if let notice = review.worktreeNotice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.amber)
                    .padding(12)
            }

            if review.linkedCheckouts.isEmpty && !review.isLoadingWorktrees {
                ContentUnavailableView(
                    "No Worktrees",
                    systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                    description: Text("Open a repository to see its linked worktrees.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(review.linkedCheckouts) { checkout in
                            row(checkout)
                            Divider()
                        }
                    }
                }
            }
        }
        .foregroundStyle(GitLoomTheme.primaryInk)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: RefreshKey(request: review.worktreeRequest, refresh: refresh)) {
            await review.loadWorktrees()
        }
    }

    private func row(_ checkout: WorktreeOverview) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: checkout.isLinked ? "point.topleft.down.to.point.bottomright.curvepath" : "folder")
                .frame(width: 18)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(checkout.displayName).font(.headline)
                    if checkout.isCurrent {
                        Text("Current").font(.caption).foregroundStyle(GitLoomTheme.mint)
                    }
                }
                Text(checkout.branch ?? (checkout.isLinked ? "Linked worktree" : "Local checkout"))
                    .font(.caption.monospaced())
                Text(checkout.path)
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(checkout.path)
                if let error = checkout.error {
                    Text(error).font(.caption).foregroundStyle(GitLoomTheme.amber)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                if let pending = checkout.pendingPaths {
                    Text(pending == 0 ? "Clean" : "\(pending) pending path\(pending == 1 ? "" : "s")")
                        .foregroundStyle(pending == 0 ? GitLoomTheme.mint : GitLoomTheme.amber)
                }
                if let upstream = checkout.upstream {
                    Text(upstream.displayTitle)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                        .help(upstream.detailSubtitle)
                }
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 85, alignment: .leading)

            Button {
                review.togglePin(checkout.path)
            } label: {
                Image(systemName: review.isPinned(checkout.path) ? "pin.fill" : "pin")
            }
            .accessibilityLabel(review.isPinned(checkout.path) ? "Unpin \(checkout.displayName)" : "Pin \(checkout.displayName)")
            .help(review.isPinned(checkout.path) ? "Unpin worktree" : "Pin worktree")

            Button("Open") {
                Task {
                    await review.workspace.openRepository(at: URL(fileURLWithPath: checkout.path, isDirectory: true))
                }
            }
            .disabled(checkout.isCurrent || checkout.error != nil)
            .accessibilityLabel("Open \(checkout.displayName)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private struct RefreshKey: Hashable {
        let request: WorktreeRequest
        let refresh: Int
    }
}

struct ReviewComparisonSheet: View {
    let review: ReviewStore
    let choices: [ReviewRef]
    @Environment(\.dismiss) private var dismiss
    @State private var baseChoice: EndpointChoice
    @State private var headChoice: EndpointChoice
    @State private var baseOID = ""
    @State private var headOID = ""
    @State private var retry = 0
    @State private var result: (ComparisonRequest, ReviewLoad<RefComparison>)?
    @State private var exportError: String?

    init(review: ReviewStore) {
        self.review = review
        let choices = review.refs
        self.choices = choices
        let current = choices.first { $0.name == "HEAD" } ?? choices.first
        let base = choices.first { $0.name.hasPrefix("refs/tags/") && $0.oid != current?.oid }
            ?? choices.first { $0.oid != current?.oid } ?? current
        self._baseChoice = State(initialValue: base.map(EndpointChoice.ref) ?? .commitID)
        self._headChoice = State(initialValue: current.map(EndpointChoice.ref) ?? .commitID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Compare Local Refs").font(.title2.bold())
                HStack(alignment: .top, spacing: 16) {
                    endpoint("Base", choice: $baseChoice, oid: $baseOID)
                    endpoint("Head", choice: $headChoice, oid: $headOID)
                }
            }
            .padding(16)
            Divider()

            ScrollView {
                comparisonContent
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(16)
            }

            Divider()
            HStack {
                if let exportError {
                    Text(exportError).font(.caption).foregroundStyle(GitLoomTheme.coral)
                }
                Spacer()
                if case .loaded(let comparison) = state {
                    Button("Export Markdown…", systemImage: "square.and.arrow.down") { export(comparison) }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .foregroundStyle(GitLoomTheme.primaryInk)
        .frame(minWidth: 560, idealWidth: 670, minHeight: 440, idealHeight: 550)
        .task(id: request) { await runComparison() }
    }

    private func endpoint(_ title: String, choice: Binding<EndpointChoice>, oid: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(title, selection: choice) {
                ForEach(choices) { ref in
                    Text(Self.label(for: ref)).tag(EndpointChoice.ref(ref))
                }
                Text("Enter commit ID…").tag(EndpointChoice.commitID)
            }
            if choice.wrappedValue == .commitID {
                TextField("Full commit ID", text: oid)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("\(title) full commit ID")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var comparisonContent: some View {
        switch state {
        case .idle:
            Text("Choose a branch or tag, or enter a full local commit ID for each side.")
                .foregroundStyle(GitLoomTheme.mutedSage)
        case .loading:
            ProgressView("Comparing local history…")
        case .failed(let error):
            VStack(alignment: .leading, spacing: 8) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(GitLoomTheme.amber)
                Button("Retry") { retry &+= 1 }
            }
        case .loaded(let comparison):
            VStack(alignment: .leading, spacing: 16) {
                if comparison.isShallow {
                    Label("Commit counts use the history available in this shallow clone.", systemImage: "info.circle")
                        .foregroundStyle(GitLoomTheme.amber)
                }
                commitSection("Only in Head", records: comparison.headOnly, count: comparison.headOnlyCount, hasMore: comparison.headHasMore)
                commitSection("Only in Base", records: comparison.baseOnly, count: comparison.baseOnlyCount, hasMore: comparison.baseHasMore)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Net File Changes").font(.headline)
                    if comparison.files.isEmpty {
                        Text("The two commit trees have no file differences.")
                            .foregroundStyle(GitLoomTheme.mutedSage)
                    }
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(comparison.files) { file in
                            HStack(alignment: .firstTextBaseline) {
                                Text(file.previousPath.map { "\($0) → \(file.path)" } ?? file.path)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                Spacer()
                                if file.isBinary {
                                    Text("Binary").foregroundStyle(GitLoomTheme.mutedSage)
                                } else {
                                    Text("+\(file.additions ?? 0)").foregroundStyle(GitLoomTheme.mint)
                                    Text("−\(file.deletions ?? 0)").foregroundStyle(GitLoomTheme.coral)
                                }
                            }
                            .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
    }

    private func commitSection(_ title: String, records: [CommitRecord], count: Int, hasMore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(title) · \(count)").font(.headline)
            if records.isEmpty {
                Text("No unique commits.").foregroundStyle(GitLoomTheme.mutedSage)
            }
            ForEach(records) { commit in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(commit.shortOID).font(.caption.monospaced()).foregroundStyle(GitLoomTheme.mutedSage)
                    Text(commit.subject).textSelection(.enabled)
                }
            }
            if hasMore {
                Text("Showing \(records.count) of \(count) commits.")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }
        }
    }

    private var request: ComparisonRequest? {
        guard let snapshot = review.workspace.snapshot,
              let base = baseChoice.ref(using: baseOID), let head = headChoice.ref(using: headOID) else { return nil }
        return ComparisonRequest(repository: snapshot.repository, session: snapshot.sessionID, base: base, head: head, retry: retry)
    }

    private var state: ReviewLoad<RefComparison> {
        guard let result, result.0 == request else { return request == nil ? .idle : .loading }
        return result.1
    }

    private func runComparison() async {
        guard let request else { return }
        guard let reader = review.workspace.gitReader as? any GitReviewing else {
            result = (request, .failed("This repository reader cannot compare commits."))
            return
        }
        let loaded: ReviewLoad<RefComparison>
        do {
            loaded = .loaded(try await reader.compare(request.base, to: request.head, in: request.repository))
        } catch {
            loaded = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled, self.request == request else { return }
        result = (request, loaded)
    }

    private func export(_ comparison: RefComparison) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "GitLoom Release Notes.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MarkdownReleaseNotes.render(comparison).write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch {
            exportError = error.localizedDescription
        }
    }

    private static func label(for ref: ReviewRef) -> String {
        if ref.name.hasPrefix("refs/heads/") { return String(ref.name.dropFirst("refs/heads/".count)) + " (branch)" }
        if ref.name.hasPrefix("refs/tags/") { return String(ref.name.dropFirst("refs/tags/".count)) + " (tag)" }
        return ref.name
    }

    private enum EndpointChoice: Hashable {
        case ref(ReviewRef)
        case commitID

        func ref(using raw: String) -> ReviewRef? {
            if case .ref(let ref) = self { return ref }
            let oid = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard [40, 64].contains(oid.utf8.count), oid.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { return nil }
            return ReviewRef(name: String(oid.prefix(12)), oid: oid)
        }
    }

    private struct ComparisonRequest: Hashable {
        let repository: RepositoryIdentity
        let session: UUID
        let base: ReviewRef
        let head: ReviewRef
        let retry: Int
    }
}
