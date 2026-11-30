import GitLoomCore
import SwiftUI

struct ReviewTimelineView: View {
    @Bindable var review: ReviewStore
    let snapshot: RepositorySnapshot
    let searchFocused: FocusState<Bool>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHistory: Bool { review.mode == .history }
    private var store: WorkspaceStore { review.workspace }

    var body: some View {
        VStack(spacing: 0) {
            heading
            if isHistory {
                searchBar
                history
            } else {
                workingTree
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(GitLoomTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isHistory ? "Commit History" : "Pending Paths")
        .task(id: store.newlyArrivedCommitOIDs) {
            guard !store.newlyArrivedCommitOIDs.isEmpty else { return }
            try? await Task.sleep(for: reduceMotion ? .milliseconds(800) : .seconds(1.5))
            if !Task.isCancelled { store.clearNewlyArrivedCommits() }
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Text(isHistory ? "Commit History" : "Pending Paths")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text(isHistory ? "\(review.commits.count)" : "\(review.workingFiles.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(GitLoomTheme.mutedSage)
                .accessibilityLabel(isHistory ? "\(review.commits.count) commits" : "\(review.workingFiles.count) paths")
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 37)
        .background(GitLoomTheme.toolbar)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(GitLoomTheme.mutedSage)
                .accessibilityHidden(true)
            TextField("Search commits", text: $review.query)
                .textFieldStyle(.plain)
                .focused(searchFocused)
                .font(.system(size: 12))
                .accessibilityLabel("Search commits in the displayed date range")
                .help("Search by message, author, commit ID, or reference in the displayed date range")
                .onSubmit {
                    if let commit = Self.orderForTimeline(review.commits).first {
                        review.selectCommit(commit.oid)
                    }
                }
            if review.query.isEmpty {
                Text("⌘F")
                    .font(.caption.monospaced())
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .accessibilityHidden(true)
            } else {
                Button {
                    review.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear commit search")
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 29)
        .background(GitLoomTheme.surfaceCard, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(searchFocused.wrappedValue ? GitLoomTheme.accent : GitLoomTheme.elevatedBorder,
                              lineWidth: searchFocused.wrappedValue ? 2 : 1)
                .allowsHitTesting(false)
        }
        .padding(8)
    }

    @ViewBuilder private var history: some View {
        if review.commits.isEmpty {
            historyEmptyState
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(dayGroups, id: \.day) { group in
                            Section {
                                ForEach(group.commits) { commit in
                                    commitRow(commit).id(commit.oid)
                                }
                            } header: {
                                dayHeader(group.day)
                            }
                        }
                    }
                }
                .onAppear {
                    if let oid = store.selectedCommitOID { scroll.scrollTo(oid) }
                }
                .onChange(of: store.selectedCommitOID) { _, oid in
                    if let oid { scroll.scrollTo(oid) }
                }
                .onChange(of: review.query) { _, query in
                    if query.isEmpty, let oid = store.selectedCommitOID { scroll.scrollTo(oid) }
                }
                .focusable()
                .onKeyPress(.upArrow) { stepHistory(by: -1); return .handled }
                .onKeyPress(.downArrow) { stepHistory(by: 1); return .handled }
                .onKeyPress(.home) {
                    if let oid = snapshot.head.currentOID, snapshot.commits.contains(where: { $0.oid == oid }) {
                        if !review.commits.contains(where: { $0.oid == oid }) { review.query = "" }
                        review.selectCommit(oid)
                    }
                    return .handled
                }
            }
        }
    }

    private var historyEmptyState: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !review.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No matching commits")
                    .font(.subheadline.weight(.semibold))
                Text("Search is limited to the displayed date range.")
                    .foregroundStyle(GitLoomTheme.mutedSage)
                Button("Clear Search") { review.query = "" }
            } else if case .unborn(let branch) = snapshot.head {
                Text("No commits on \(branch)")
                    .font(.subheadline.weight(.semibold))
                Button("Show Working Tree") { review.mode = .workingTree }
            } else {
                Text("No commits in this date range")
                    .font(.subheadline.weight(.semibold))
                if snapshot.latestCommitDate != nil {
                    Button("Show Latest 7 Days of Commits") {
                        Task { await store.jumpToLatestActivity() }
                    }
                    .multilineTextAlignment(.leading)
                }
            }
        }
        .font(.caption)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayHeader(_ day: Date) -> some View {
        var format = Date.FormatStyle().month(.abbreviated).day().year()
        format.timeZone = snapshot.period.timeZone
        return Text(day, format: format)
            .font(.caption.weight(.semibold))
            .foregroundStyle(GitLoomTheme.mutedSage)
            .padding(.horizontal, 11)
            .frame(minHeight: 25)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GitLoomTheme.toolbar)
            .overlay(alignment: .bottom) { Rectangle().fill(GitLoomTheme.hairline).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }

    private func commitRow(_ commit: CommitRecord) -> some View {
        let isSelected = commit.oid == store.selectedCommitOID
        let isHead = commit.oid == snapshot.head.currentOID
        let isNew = store.newlyArrivedCommitOIDs.contains(commit.oid)
        return Button {
            review.selectCommit(commit.oid)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if commit.isMerge {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(GitLoomTheme.accent)
                            .accessibilityLabel("Merge commit")
                    }
                    Text(commit.subject.isEmpty ? "Commit \(commit.shortOID)" : commit.subject)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if isNew {
                        Text("New").font(.caption2.weight(.semibold))
                            .foregroundStyle(GitLoomTheme.accent)
                    }
                }
                HStack(spacing: 6) {
                    Text(commit.shortOID).font(.caption.monospaced())
                    if isHead {
                        Text("HEAD").font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(GitLoomTheme.accent)
                    }
                    Spacer(minLength: 0)
                    Text(commit.authorName).font(.caption).lineLimit(1)
                }
                .foregroundStyle(GitLoomTheme.mutedSage)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(minHeight: 45)
            .modifier(ReviewSelectionRow(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(commit.subject)
    }

    private var workingTree: some View {
        ScrollView {
            if review.workingFiles.isEmpty {
                Label("Working tree is clean", systemImage: "checkmark.circle")
                    .foregroundStyle(GitLoomTheme.mint)
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(review.workingFiles) { entry in
                        workingRow(entry)
                    }
                }
            }
        }
    }

    private func workingRow(_ entry: WorkingTreeEntry) -> some View {
        let isSelected = entry.path == review.selectedPath
        return Button {
            review.selectFile(entry.path)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Label(entry.originalPath.map { "\($0) → \(entry.path)" } ?? entry.path, systemImage: "doc.text")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        workingFlags(entry)
                        Spacer(minLength: 4)
                        workingTotals(entry)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        workingFlags(entry)
                        workingTotals(entry)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .modifier(ReviewSelectionRow(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(entry.path)
    }

    private func workingFlags(_ entry: WorkingTreeEntry) -> some View {
        HStack(spacing: 5) {
            if entry.isConflicted { Text("Conflicted").foregroundStyle(GitLoomTheme.coral) }
            if entry.isStaged { Text("Staged").foregroundStyle(GitLoomTheme.mint) }
            if entry.isUnstaged { Text("Unstaged").foregroundStyle(GitLoomTheme.amber) }
            if entry.isUntracked { Text("Untracked").foregroundStyle(GitLoomTheme.sky) }
        }
        .font(.caption2.weight(.medium))
    }

    private func workingTotals(_ entry: WorkingTreeEntry) -> some View {
        ReviewChangeTotals(additions: entry.additions, deletions: entry.deletions, isBinary: entry.isBinary)
    }

    static func orderForTimeline(_ commits: [CommitRecord]) -> [CommitRecord] {
        commits.sorted { $0.committerDate > $1.committerDate }
    }

    private var dayGroups: [(day: Date, commits: [CommitRecord])] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = snapshot.period.timeZone
        let groups = Dictionary(grouping: Self.orderForTimeline(review.commits)) {
            calendar.startOfDay(for: $0.committerDate)
        }
        return groups.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    private func stepHistory(by offset: Int) {
        guard let oid = ReviewTimelineView.adjacentCommit(
            in: review.commits, selected: store.selectedCommitOID, offset: offset
        ) else { return }
        review.selectCommit(oid)
    }

    static func adjacentCommit(in commits: [CommitRecord], selected: String?, offset: Int) -> String? {
        let ordered = orderForTimeline(commits)
        guard let index = ordered.firstIndex(where: { $0.oid == selected }) else { return ordered.first?.oid }
        let next = ordered.index(index, offsetBy: offset)
        return ordered.indices.contains(next) ? ordered[next].oid : nil
    }
}

struct ReviewSelectionRow: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? GitLoomTheme.selected : Color.clear)
            .overlay(alignment: .leading) {
                if isSelected { Rectangle().fill(GitLoomTheme.accent).frame(width: 2) }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(GitLoomTheme.hairline).frame(height: 1) }
            .contentShape(Rectangle())
    }
}
