import AppKit
import GitLoomCore
import SwiftUI

/// Root native workspace and repository-open recovery for GitLoom.
public struct MainWorkspaceView: View {
    @Bindable private var store: WorkspaceStore
    @State private var review: ReviewStore
    @State private var isWorktreeOverviewPresented = false

    public init(store: WorkspaceStore) {
        self.store = store
        _review = State(initialValue: ReviewStore(workspace: store))
    }

    public var body: some View {
        @Bindable var review = review

        GeometryReader { geometry in
            if let snapshot = store.snapshot {
                ReviewWorkspaceView(
                    review: review,
                    snapshot: snapshot,
                    width: geometry.size.width,
                    onOpenRepository: presentOpenPanel
                )
            } else {
                ScrollView {
                    welcome
                        .frame(minHeight: geometry.size.height)
                }
            }
        }
        .frame(minWidth: 700, minHeight: 540)
        .background(GitLoomTheme.canvas.ignoresSafeArea())
        .tint(GitLoomTheme.accent)
        .sheet(item: $store.activeExportDraft) { draft in
            ReportExportPresentation(store: store, draft: draft)
        }
        .sheet(isPresented: $review.isComparePresented) {
            ReviewComparisonSheet(review: review)
        }
        .sheet(isPresented: $isWorktreeOverviewPresented) {
            VStack(alignment: .trailing, spacing: 0) {
                WorktreeOverviewView(review: review)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                reviewDivider
                Button("Done") { isWorktreeOverviewPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .padding(12)
            }
            .frame(width: 620, height: 480)
        }
        .onChange(of: store.activeRepository?.id) { _, _ in
            review.resetForRepository()
            if store.activeRepository != nil { isWorktreeOverviewPresented = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard store.activeRepository != nil else { return }
            Task { await store.refreshNow() }
        }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(GitLoomTheme.lime)
                .frame(width: 72, height: 72)
                .background(GitLoomTheme.forest, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text("GitLoom")
                    .font(.system(size: 32, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Inspect local Git history and export PDF snapshots.")
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }

            Button(action: presentOpenPanel) {
                Label("Open Repository…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(ReviewToolbarButtonStyle(primary: true))

            if review.hasPinnedWorktrees {
                Button {
                    isWorktreeOverviewPresented = true
                } label: {
                    Label("Pinned Worktrees", systemImage: "pin")
                }
                .buttonStyle(ReviewToolbarButtonStyle())
            }

            if store.isRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Opening repository…")
                }
                .foregroundStyle(GitLoomTheme.mutedSage)
            }

            if let error = store.lastError {
                errorRecovery(error)
                    .frame(maxWidth: 520)
            }
            if !store.recentRepositories.isEmpty {
                recentRepositories
                    .frame(maxWidth: 520)
            }

            Label("Local · Read-only", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .foregroundStyle(GitLoomTheme.primaryInk)
    }

    private func errorRecovery(_ error: RepositoryOpenError) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Unable to Open Repository", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(GitLoomTheme.coral)

            Text(error.errorDescription ?? error.localizedDescription)
                .font(.callout)
            Text(error.recoverySuggestionText)
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)

            if case .folderNotFound(let missingPath) = error, store.recentRepositories.contains(missingPath) {
                Button("Remove Missing Path") { store.removeRecentRepository(missingPath) }
                    .buttonStyle(ReviewToolbarButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .gitLoomCard(cornerRadius: 8, padding: 12)
    }

    private var recentRepositories: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent Repositories")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(12)

            ForEach(store.recentRepositories, id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                Rectangle().fill(GitLoomTheme.hairline).frame(height: 1)
                HStack(spacing: 10) {
                    Button {
                        Task { await store.openRepository(at: url) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder")
                                .foregroundStyle(GitLoomTheme.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(url.lastPathComponent).fontWeight(.medium)
                                Text(path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(GitLoomTheme.mutedSage)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        store.removeRecentRepository(path)
                    } label: {
                        Image(systemName: "xmark.circle")
                            .foregroundStyle(GitLoomTheme.mutedSage)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from Recent Repositories")
                    .accessibilityLabel("Remove \(url.lastPathComponent) from recent repositories")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(GitLoomTheme.surfaceCard, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(GitLoomTheme.elevatedBorder) }
    }

    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Repository"
        panel.message = "Choose a local Git repository or linked worktree folder."

        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.openRepository(at: url) }
        }
    }
}
