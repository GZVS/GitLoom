import AppKit
import GitLoomCore
import SwiftUI

struct ReviewDetailView: View {
    @Bindable var review: ReviewStore
    let snapshot: RepositorySnapshot
    @State private var isMessagePresented = false

    private var store: WorkspaceStore { review.workspace }
    private var changedFile: ChangedFileStat? { review.changedFiles.first { $0.path == review.selectedPath } }

    var body: some View {
        VStack(spacing: 0) {
            if review.mode == .workingTree {
                workingTreeDetail
            } else {
                historyDetail
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(GitLoomTheme.surfaceCard)
        .clipped()
    }

    @ViewBuilder private var historyDetail: some View {
        if let commit = review.selectedCommit {
            commitHeader(commit)
            if review.detail == .diff || (review.detail == .fileHistory && !review.isFolderHistory) {
                changedFiles
            }
        }
        detailTabs

        switch review.detail {
        case .diff:
            if let changedFile {
                patchHeading(path: changedFile.path, additions: changedFile.additions,
                             deletions: changedFile.deletions, isBinary: changedFile.isBinary)
                patch
            } else if review.selectedCommit == nil {
                detailMessage("Select a commit to inspect its changes.", systemImage: "doc.text.magnifyingglass")
            }
        case .fileHistory:
            pathHistory
        case .branchMap:
            ScrollView([.vertical, .horizontal]) {
                BranchMapView(store: store)
                    .padding(12)
                    .frame(minWidth: 360)
            }
        case .activity:
            activity
        }
    }

    private func commitHeader(_ commit: CommitRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        if commit.oid == snapshot.head.currentOID {
                            tag("HEAD", tint: GitLoomTheme.mint, background: GitLoomTheme.additionBackground)
                        }
                        ForEach(commit.refBadges.filter { $0.kind != .head }) { ref in
                            tag(ref.name, tint: GitLoomTheme.accent, background: GitLoomTheme.selectedTab)
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(commit.oid, forType: .string)
                        } label: {
                            Label(commit.shortOID, systemImage: "doc.on.doc")
                                .font(.caption.monospaced())
                                .foregroundStyle(GitLoomTheme.mutedSage)
                        }
                        .buttonStyle(.plain)
                        .help("Copy full commit ID \(commit.oid)")
                        .accessibilityLabel("Copy full commit ID \(commit.oid)")
                    }
                }
                .scrollIndicators(.never)
            }

            Text(commit.subject.isEmpty ? "Commit \(commit.shortOID)" : commit.subject)
                .font(.system(size: 25, weight: .semibold))
                .tracking(-0.45)
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 5) {
                Text(commit.authorName)
                    .lineLimit(1)
                    .help("\(commit.authorName) <\(commit.authorEmail)>")
                    .accessibilityLabel("\(commit.authorName), \(commit.authorEmail)")
                Text("·").accessibilityHidden(true)
                Text(commitDate(commit.committerDate))
                    .lineLimit(1)
                    .help("Committer time · \(snapshot.period.timeZoneIdentifier)")
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(GitLoomTheme.mutedSage)

            Label(comparison(for: commit).descriptionLabel, systemImage: "arrow.left.arrow.right")
                .font(.caption)
                .foregroundStyle(commit.isShallowBoundary ? GitLoomTheme.amber : GitLoomTheme.mutedSage)
                .lineLimit(2)

            if !commit.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Show Commit Message") { isMessagePresented = true }
                    .buttonStyle(.link)
                    .font(.caption)
                    .popover(isPresented: $isMessagePresented, arrowEdge: .bottom) {
                        ScrollView {
                            Text(commit.body.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(13)
                        }
                        .frame(width: 380, height: 150)
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    @ViewBuilder private var changedFiles: some View {
        if let message = store.selectedCommitDiffError {
            detailMessage(message, systemImage: "exclamationmark.triangle", retry: {
                store.selectCommit(store.selectedCommitOID)
            })
            .overlay(alignment: .bottom) { reviewDivider }
        } else if store.selectedCommitDiff == nil {
            loading("Loading changed files…")
                .overlay(alignment: .bottom) { reviewDivider }
        } else if review.changedFiles.isEmpty {
            if review.selectedCommit?.isShallowBoundary == true {
                detailMessage("File changes are unavailable at this shallow boundary.", systemImage: "scissors")
            } else {
                detailMessage("This comparison has no changed files.", systemImage: "doc.text")
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.changedFiles) { file in changedFileRow(file) }
                }
            }
            .frame(height: min(111, CGFloat(review.changedFiles.count) * 29))
            .accessibilityLabel("Changed files")
            .overlay(alignment: .bottom) { reviewDivider }
        }
    }

    private func changedFileRow(_ file: ChangedFileStat) -> some View {
        let selected = file.path == review.selectedPath
        return Button {
            review.selectFile(file.path)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .accessibilityHidden(true)
                Text(file.previousPath.map { "\($0) → \(file.path)" } ?? file.path)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                ReviewChangeTotals(additions: file.additions, deletions: file.deletions, isBinary: file.isBinary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 29)
            .modifier(ReviewSelectionRow(isSelected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(file.changeKind.rawValue.capitalized): \(file.path)")
    }

    private var detailTabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(ReviewDetail.allCases) { detail in
                    detailTab(detail.rawValue, isSelected: review.detail == detail) {
                        if detail == .fileHistory { review.showFileHistory() }
                        else { review.detail = detail }
                    }
                }
            }
            .padding(.horizontal, 9)
        }
        .scrollIndicators(.never)
        .overlay(alignment: .bottom) { reviewDivider }
        .accessibilityLabel("Commit detail views")
    }

    @ViewBuilder private var workingTreeDetail: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Working Tree")
                .font(.caption.weight(.semibold))
                .foregroundStyle(GitLoomTheme.mutedSage)
            Text("Local changes")
                .font(.system(size: 25, weight: .semibold))
                .tracking(-0.45)
                .accessibilityAddTraits(.isHeader)
            Text("Observed \(commitDate(snapshot.workingTree.observedAt))")
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)

        if let file = review.selectedWorkingFile {
            HStack(spacing: 6) {
                ForEach(ReviewStage.allCases) { stage in
                    detailTab(stage.rawValue, isSelected: review.activeStage == stage) { review.stage = stage }
                        .disabled(!review.availableStages.contains(stage))
                        .opacity(review.availableStages.contains(stage) ? 1 : 0.45)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .overlay(alignment: .bottom) { reviewDivider }
            .accessibilityLabel("Working tree comparison")
            let hasSeparateStageTotals = review.availableStages.count == 1
            patchHeading(
                path: file.path,
                additions: hasSeparateStageTotals ? file.additions : nil,
                deletions: hasSeparateStageTotals ? file.deletions : nil,
                isBinary: file.isBinary
            )
            patch
        } else {
            detailMessage("Working tree is clean.", systemImage: "checkmark.circle")
        }
    }

    private func detailTab(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? GitLoomTheme.accent : GitLoomTheme.mutedSage)
                .padding(.horizontal, 7)
                .frame(minHeight: 34)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Rectangle().fill(GitLoomTheme.accent).frame(height: 2).padding(.bottom, 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func patchHeading(path: String, additions: Int?, deletions: Int?, isBinary: Bool) -> some View {
        HStack(spacing: 7) {
            Label(path, systemImage: "doc.text")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            Spacer(minLength: 0)
            ReviewChangeTotals(additions: additions, deletions: deletions, isBinary: isBinary)
            if case .loaded(let patch) = review.patchState, patch.status.message == nil {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(patch.text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .help("Copy Patch")
                .accessibilityLabel("Copy Patch")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 35)
        .background(GitLoomTheme.toolbar)
        .overlay(alignment: .bottom) { reviewDivider }
    }

    @ViewBuilder private var patch: some View {
        switch review.patchState {
        case .idle, .loading:
            if review.patchRequest != nil {
                loading("Loading patch…")
            } else {
                detailMessage("No patch available for this file.", systemImage: "doc.text")
            }
        case .failed(let message):
            detailMessage(message, systemImage: "exclamationmark.triangle", retry: review.retryPatch)
        case .loaded(let patch):
            if let message = patch.status.message {
                detailMessage(message, systemImage: "doc.text")
            } else {
                ReviewPatchView(text: patch.text)
                    .equatable()
            }
        }
    }

    private var pathHistory: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(review.historyTitle, systemImage: review.isFolderHistory ? "folder" : "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(review.historyTitle)
                Spacer(minLength: 0)
                if review.isFolderHistory {
                    Button("Back to Activity") { review.detail = .activity }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 35)
            .background(GitLoomTheme.toolbar)
            .overlay(alignment: .bottom) { reviewDivider }

            switch review.historyState {
            case .idle, .loading:
                if review.historyRequest != nil {
                    loading("Loading history…")
                } else {
                    detailMessage("Select a changed file to see its history.", systemImage: "clock")
                }
            case .failed(let message):
                detailMessage(message, systemImage: "exclamationmark.triangle", retry: review.retryHistory)
            case .loaded(let commits):
                if commits.count >= CLIGitReader.historyLimit {
                    Label("Showing up to \(CLIGitReader.historyLimit) commits", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                if commits.isEmpty {
                    detailMessage("No commits found for this path.", systemImage: "clock")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(commits) { commit in historyRow(commit) }
                        }
                    }
                }
            }
        }
    }

    private func historyRow(_ commit: CommitRecord) -> some View {
        Button {
            Task { await review.jumpToCommit(commit) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(GitLoomTheme.accent)
                    .accessibilityHidden(true)
                Text(commit.subject)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(commit.shortOID)
                    .font(.caption.monospaced())
                    .foregroundStyle(GitLoomTheme.mutedSage)
                Text(commitDate(commit.committerDate))
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .modifier(ReviewSelectionRow(isSelected: false))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Open this commit in the timeline")
    }

    private var activity: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    metric("Commits in range", value: snapshot.commitsInRangeCount)
                    metric("Merges", value: snapshot.mergesInRangeCount)
                    metric(LayoutMetrics.localBranchTipsCardTitle, value: snapshot.localBranchTipsInRangeCount)
                    metric("Pending paths", value: snapshot.workingTree.pendingPathsCount)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Folder Activity").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        ReviewChangeTotals(additions: snapshot.totalFolderAdditions, deletions: snapshot.totalFolderDeletions)
                    }
                    Text("Non-merge commits · \(snapshot.period.formattedRangeLabel)")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
                if case .partial(let processed, let total) = snapshot.folderActivityCoverage {
                    Label("Partial coverage: \(processed) of \(total) non-merge commits", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.amber)
                }
                if snapshot.folderActivity.isEmpty {
                    Text("No folder changes in this date range.")
                        .font(.callout)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                } else {
                    let greatestChurn = max(1, snapshot.folderActivity.first?.totalChangedLines ?? 1)
                    LazyVStack(spacing: 0) {
                        ForEach(snapshot.folderActivity) { folder in
                            folderRow(folder, greatestChurn: greatestChurn)
                        }
                    }
                    .background(GitLoomTheme.surfaceCard, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(GitLoomTheme.elevatedBorder) }
                }
            }
            .padding(13)
        }
    }

    private func metric(_ name: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value, format: .number)
                .font(.system(size: 21, weight: .semibold).monospacedDigit())
                .foregroundStyle(GitLoomTheme.accent)
            Text(name)
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .gitLoomCard(cornerRadius: 7, padding: 9)
        .accessibilityElement(children: .combine)
    }

    private func folderRow(_ folder: FolderActivityStat, greatestChurn: Int) -> some View {
        Button {
            review.showFolderHistory(folder)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Label(folder.folderName, systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    ReviewChangeTotals(additions: folder.additions, deletions: folder.deletions)
                    Image(systemName: "chevron.right").font(.caption2)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                        .accessibilityHidden(true)
                }
                GeometryReader { geometry in
                    Capsule().fill(GitLoomTheme.hairline)
                        .overlay(alignment: .leading) {
                            Capsule().fill(GitLoomTheme.accent)
                                .frame(width: min(geometry.size.width, geometry.size.width * CGFloat(folder.totalChangedLines) / CGFloat(greatestChurn)))
                        }
                }
                .frame(height: 3)
                .accessibilityHidden(true)
                Text("\(folder.touchedFilesCount) files" + (folder.binaryFilesCount > 0 ? " · \(folder.binaryFilesCount) binary" : ""))
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }
            .padding(9)
            .modifier(ReviewSelectionRow(isSelected: false))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Show commits touching this folder")
    }

    private func tag(_ title: String, tint: Color, background: Color) -> some View {
        Text(title)
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(background, in: RoundedRectangle(cornerRadius: 4))
    }

    private func commitDate(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        format.timeZone = snapshot.period.timeZone
        return date.formatted(format)
    }

    private func comparison(for commit: CommitRecord) -> ComparisonBasis {
        if let diff = store.selectedCommitDiff, diff.commitOID == commit.oid { return diff.comparison }
        if commit.isShallowBoundary {
            return .unavailableShallowParent(oid: commit.unavailableShallowParentOIDs.sorted().first ?? commit.oid)
        }
        guard let parent = commit.parentOIDs.first else { return .rootEmptyTree }
        return commit.isMerge ? .firstParentOfMerge(oid: parent, totalParents: commit.parentOIDs.count) : .parent(oid: parent)
    }

    private func detailMessage(_ message: String, systemImage: String, retry: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(message, systemImage: systemImage)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let retry { Button("Retry", action: retry).buttonStyle(.link) }
        }
        .font(.caption)
        .foregroundStyle(GitLoomTheme.mutedSage)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func loading(_ message: String) -> some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            Text(message).font(.caption).foregroundStyle(GitLoomTheme.mutedSage)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct ReviewChangeTotals: View {
    let additions: Int?
    let deletions: Int?
    var isBinary = false

    var body: some View {
        HStack(spacing: 6) {
            if isBinary {
                Text("Binary").foregroundStyle(GitLoomTheme.amber)
            } else {
                if let additions { Text("+\(additions)").foregroundStyle(GitLoomTheme.mint) }
                if let deletions { Text("−\(deletions)").foregroundStyle(GitLoomTheme.coral) }
            }
        }
        .font(.caption.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
