import GitLoomCore
import SwiftUI

@MainActor
public struct ReviewWorkspaceCommands {
    public let find: () -> Void
    public let previous: () -> Void
    public let next: () -> Void
    public let head: () -> Void
}

public extension FocusedValues {
    @Entry var gitLoomReviewCommands: ReviewWorkspaceCommands?
}

struct ReviewWorkspaceView: View {
    @Bindable var review: ReviewStore
    let snapshot: RepositorySnapshot
    let width: CGFloat
    let onOpenRepository: () -> Void

    @FocusState private var searchFocused: Bool
    @State private var wantsSearchFocus = false
    @State private var customStart: Date = .now
    @State private var customEnd: Date = .now

    private var store: WorkspaceStore { review.workspace }
    private var railWidth: CGFloat { width < 850 ? 114 : 140 }
    private var timelineWidth: CGFloat { max(178, width * (width < 850 ? 0.26 : 0.34)) }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            contextBar
            if store.period.preset == .custom { customPeriodBar }
            if store.isStaleSnapshot || !snapshot.unavailableNotices.isEmpty { notices }

            HStack(spacing: 0) {
                repositoryRail.frame(width: railWidth)
                Divider()
                if review.mode == .worktrees {
                    WorktreeOverviewView(review: review)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ReviewTimelineView(review: review, snapshot: snapshot, searchFocused: $searchFocused)
                        .frame(width: timelineWidth)
                    Divider()
                    ReviewDetailView(review: review, snapshot: snapshot)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxHeight: .infinity)
            statusBar
        }
        .foregroundStyle(GitLoomTheme.primaryInk)
        .background(GitLoomTheme.surfaceCard)
        .task(id: review.patchRequest) { await review.loadPatch() }
        .task(id: review.historyRequest) { await review.loadHistory() }
        .task(id: review.mode == .worktrees ? nil : review.worktreeRequest) {
            if review.mode != .worktrees { await review.loadWorktrees() }
        }
        .onChange(of: store.period, initial: true) { _, period in
            customStart = period.startInstant
            customEnd = period.endDayStart
        }
        .onChange(of: review.mode) { _, mode in
            if mode != .history { searchFocused = false }
            if mode == .history && wantsSearchFocus {
                searchFocused = true
                wantsSearchFocus = false
            }
        }
        .focusedSceneValue(\.gitLoomReviewCommands, ReviewWorkspaceCommands(
            find: focusSearch,
            previous: { stepHistory(by: -1) },
            next: { stepHistory(by: 1) },
            head: jumpToHead
        ))
    }

    private var titleBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .foregroundStyle(GitLoomTheme.lime)
                .frame(width: 26, height: 26)
                .background(GitLoomTheme.forest, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            Text("GitLoom").font(.system(size: 14, weight: .semibold))
            Text(snapshot.repository.displayName)
                .font(.subheadline)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 10)

            Button {
                review.isComparePresented = true
            } label: {
                Label("Compare", systemImage: "arrow.left.arrow.right")
            }
            .buttonStyle(ReviewToolbarButtonStyle())
            .disabled(review.refs.isEmpty)

            Button {
                store.openExportSheet()
            } label: {
                Label("Report", systemImage: "doc.richtext")
            }
            .buttonStyle(ReviewToolbarButtonStyle(primary: true))
            .accessibilityLabel("Export PDF Report")
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 47)
        .background(GitLoomTheme.toolbar)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    private var contextBar: some View {
        HStack(spacing: 8) {
            repositoryMenu

            Label(branchName, systemImage: "arrow.triangle.branch")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .foregroundStyle(GitLoomTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(GitLoomTheme.selectedTab, in: RoundedRectangle(cornerRadius: 4))
                .help(snapshot.head.summaryLabel)

            if snapshot.repository.isLinkedWorktree {
                Image(systemName: "rectangle.connected.to.line.below")
                    .help("Linked worktree")
                    .accessibilityLabel("Linked worktree")
            }
            if snapshot.repository.isShallowRepository {
                Image(systemName: "scissors")
                    .foregroundStyle(GitLoomTheme.amber)
                    .help("Shallow clone")
                    .accessibilityLabel("Shallow clone")
            }
            Spacer(minLength: 8)

            Text(snapshot.period.formattedRangeLabel)
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .lineLimit(1)
                .help("Displayed period · \(snapshot.period.timeZoneIdentifier)")

            Menu {
                ForEach(PeriodPreset.allCases) { preset in
                    Button {
                        Task { await store.selectPreset(preset) }
                    } label: {
                        if preset == store.period.preset {
                            Label(preset.rawValue, systemImage: "checkmark")
                        } else {
                            Text(preset.rawValue)
                        }
                    }
                }
            } label: {
                Text(store.period.preset.rawValue).fixedSize()
            }
            .fixedSize()
            .accessibilityLabel("Reporting period")
            .accessibilityValue(store.period.preset.rawValue)

            Button {
                Task { await store.refreshNow() }
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.mini).frame(width: 13, height: 13)
                } else {
                    Image(systemName: "arrow.clockwise").frame(width: 13, height: 13)
                }
            }
            .buttonStyle(ReviewToolbarButtonStyle())
            .disabled(store.isRefreshing)
            .help("Refresh repository")
            .accessibilityLabel("Refresh repository")
        }
        .font(.caption)
        .padding(.horizontal, 13)
        .frame(minHeight: 40)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    private var repositoryMenu: some View {
        Menu {
            Button("Open Repository…", action: onOpenRepository)
            if !store.recentRepositories.isEmpty {
                Menu("Recent Repositories") {
                    ForEach(store.recentRepositories, id: \.self) { path in
                        Button(path) { open(path) }
                    }
                }
            }
            Button(review.isCurrentRepoPinned ? "Unpin Repository" : "Pin Repository") {
                review.toggleCurrentPin()
            }
            Divider()
            Button("Close Repository") { store.closeRepository() }
        } label: {
            Image(systemName: "folder")
        }
        .fixedSize()
        .help("Open or switch repository")
        .accessibilityLabel("Open or switch repository")
    }

    private var customPeriodBar: some View {
        HStack(spacing: 12) {
            DatePicker("From", selection: $customStart, displayedComponents: .date)
            DatePicker("To", selection: $customEnd, displayedComponents: .date)
            Button("Apply") {
                Task { await store.updateCustomPeriod(startDate: customStart, endDate: customEnd) }
            }
            .buttonStyle(ReviewToolbarButtonStyle())
            Spacer(minLength: 4)
            Text(store.period.timeZoneIdentifier)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .lineLimit(1)
                .help("Reporting time zone")
        }
        .font(.caption)
        .environment(\.timeZone, store.period.timeZone)
        .padding(.horizontal, 13)
        .frame(minHeight: 39)
        .background(GitLoomTheme.toolbar)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    private var repositoryRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                railHeading("Checkouts")

                railButton(
                    snapshot.repository.displayName,
                    icon: "folder",
                    isSelected: true,
                    isCheckout: true,
                    help: snapshot.repository.workingTreePath
                ) {
                    review.mode = .history
                }

                ForEach(review.linkedCheckouts.filter { !$0.isCurrent }, id: \.path) { checkout in
                    railButton(checkout.displayName, icon: "arrow.triangle.branch", help: checkout.path) {
                        open(checkout.path)
                    }
                }

                railHeading("Workspace").padding(.top, 12)
                railButton("History", icon: "clock", isSelected: review.mode == .history) {
                    review.mode = .history
                }
                railButton("Working Tree", icon: "doc.on.doc", isSelected: review.mode == .workingTree) {
                    review.mode = .workingTree
                }
                railButton("Worktrees", icon: "rectangle.connected.to.line.below", isSelected: review.mode == .worktrees) {
                    review.mode = .worktrees
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 11)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(GitLoomTheme.surfaceElevated)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Repository and workspace navigation")
    }

    private func railHeading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(GitLoomTheme.mutedSage)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func railButton(
        _ title: String,
        icon: String,
        isSelected: Bool = false,
        isCheckout: Bool = false,
        help: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(isCheckout ? GitLoomTheme.lime : GitLoomTheme.accent)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            .padding(.horizontal, 7)
            .frame(minHeight: 31)
            .foregroundStyle(isCheckout ? .white : GitLoomTheme.primaryInk)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isCheckout ? GitLoomTheme.forest : GitLoomTheme.selectedTab)
                }
            }
            .overlay(alignment: .leading) {
                if isSelected && !isCheckout {
                    Capsule().fill(GitLoomTheme.accent).frame(width: 2, height: 18).padding(.leading, 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(help ?? title)
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.isStaleSnapshot {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Showing previous snapshot. Refresh failed.", systemImage: "exclamationmark.triangle")
                            .fontWeight(.semibold)
                        if let warning = store.staleRefreshWarning { Text(warning) }
                    }
                    Spacer(minLength: 4)
                    Button("Retry") { Task { await store.refreshNow() } }
                }
            }
            ForEach(snapshot.unavailableNotices) { notice in
                Label(notice.message, systemImage: "info.circle")
            }
        }
        .font(.caption)
        .foregroundStyle(GitLoomTheme.amber)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GitLoomTheme.warningBackground)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    private var statusBar: some View {
        HStack(spacing: 9) {
            Label("Local · Read-only", systemImage: "lock.shield")
                .foregroundStyle(GitLoomTheme.mint)
            Spacer(minLength: 4)
            Button {
                review.mode = .workingTree
            } label: {
                Text("\(snapshot.workingTree.pendingPathsCount) pending paths")
            }
            .buttonStyle(.plain)
            .help("Open Working Tree")
            Text("·").accessibilityHidden(true)
            Text("\(snapshot.upstreamStatus.displayTitle) · Local upstream")
                .lineLimit(1)
                .help(snapshot.upstreamStatus.detailSubtitle)
        }
        .font(.caption)
        .foregroundStyle(GitLoomTheme.mutedSage)
        .padding(.horizontal, 13)
        .frame(minHeight: 28)
        .background(GitLoomTheme.toolbar)
        .overlay(alignment: .top) { reviewDivider }
    }

    private var branchName: String {
        switch snapshot.head {
        case .attached(let branch, _), .unborn(let branch): branch
        case .detached: "Detached HEAD"
        }
    }

    private func open(_ path: String) {
        Task { await store.openRepository(at: URL(fileURLWithPath: path)) }
    }

    private func focusSearch() {
        if review.mode == .history {
            searchFocused = true
        } else {
            wantsSearchFocus = true
            review.mode = .history
        }
    }

    private func stepHistory(by offset: Int) {
        guard review.mode == .history,
              let oid = ReviewTimelineView.adjacentCommit(in: review.commits, selected: store.selectedCommitOID, offset: offset) else { return }
        review.selectCommit(oid)
    }

    private func jumpToHead() {
        guard let oid = snapshot.head.currentOID,
              snapshot.commits.contains(where: { $0.oid == oid }) else { return }
        review.mode = .history
        if !review.commits.contains(where: { $0.oid == oid }) { review.query = "" }
        review.selectCommit(oid)
    }
}

struct ReviewToolbarButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .foregroundStyle(primary ? GitLoomTheme.limeInk : GitLoomTheme.primaryInk)
            .background(primary ? GitLoomTheme.lime : GitLoomTheme.surfaceCard, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(primary ? GitLoomTheme.lime : GitLoomTheme.elevatedBorder)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.76 : 1) : 0.45)
    }
}

var reviewDivider: some View {
    Rectangle().fill(GitLoomTheme.elevatedBorder).frame(height: 1).accessibilityHidden(true)
}
