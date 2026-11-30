import SwiftUI
import GitLoomCore

/// Segmented panel switching between non-merge Folder Activity for the reporting period
/// and current point-in-time Working Tree Changes.
public struct FileActivityView: View {
    public enum ActivityTab: String, CaseIterable, Identifiable {
        case folderActivity = "Folder Activity (Period)"
        case workingTree = "Working Tree Changes"

        public var id: String { rawValue }
    }

    public let snapshot: RepositorySnapshot
    @State private var selectedTab: ActivityTab = .folderActivity

    public init(snapshot: RepositorySnapshot) {
        self.snapshot = snapshot
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("File Activity", systemImage: "folder.badge.plus")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.primaryInk)

                Spacer()

                Picker("Activity view", selection: $selectedTab) {
                    ForEach(ActivityTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
            }

            switch selectedTab {
            case .folderActivity:
                folderActivitySection
            case .workingTree:
                workingTreeSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .gitLoomCard(cornerRadius: 12, padding: 14)
    }

    // MARK: - Folder Activity (Period)

    private var folderActivitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Total \(snapshot.totalFolderChangedLines) lines")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(GitLoomTheme.primaryInk)
                Text("+\(snapshot.totalFolderAdditions)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(GitLoomTheme.mint)
                Text("-\(snapshot.totalFolderDeletions)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(GitLoomTheme.coral)
                Spacer()
                Text("Non-merge commits only")
                    .font(.caption2)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }

            if case .partial(let processed, let total) = snapshot.folderActivityCoverage {
                Label(
                    "Partial coverage: computed folder churn across \(processed) of \(total) non-merge commits.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(GitLoomTheme.amber)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(GitLoomTheme.amber.opacity(0.12))
                )
            }

            if snapshot.folderActivity.isEmpty {
                Text("No non-merge folder churn recorded in \(snapshot.period.formattedRangeLabel).")
                    .font(.callout)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .padding(.vertical, 16)
            } else {
                let maxChanged = max(1, snapshot.folderActivity.map(\.totalChangedLines).max() ?? 1)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(snapshot.folderActivity) { stat in
                            folderRow(stat, maxChanged: maxChanged)
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 260)
            }
        }
    }

    private func folderRow(_ stat: FolderActivityStat, maxChanged: Int) -> some View {
        let ratio = CGFloat(stat.totalChangedLines) / CGFloat(maxChanged)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(stat.folderName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.primaryInk)

                Text("\(stat.touchedFilesCount) file\(stat.touchedFilesCount == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(GitLoomTheme.mutedSage)

                if stat.binaryFilesCount > 0 {
                    Text("\(stat.binaryFilesCount) Binary")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(GitLoomTheme.amber)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("+\(stat.additions)")
                        .foregroundStyle(GitLoomTheme.mint)
                    Text("-\(stat.deletions)")
                        .foregroundStyle(GitLoomTheme.coral)
                    Text("(\(stat.totalChangedLines))")
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
                .font(.caption.monospacedDigit())
            }

            GeometryReader { geo in
                let barWidth = max(4, geo.size.width * ratio)
                let addShare = stat.totalChangedLines > 0
                    ? CGFloat(stat.additions) / CGFloat(stat.totalChangedLines)
                    : 1.0

                HStack(spacing: 0) {
                    Rectangle()
                        .fill(GitLoomTheme.mint)
                        .frame(width: barWidth * addShare)
                    Rectangle()
                        .fill(GitLoomTheme.coral)
                        .frame(width: barWidth * (1.0 - addShare))
                }
                .clipShape(Capsule())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 6)
            .background(Capsule().fill(GitLoomTheme.canvas.opacity(0.65)))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(GitLoomTheme.surfaceElevated.opacity(0.65))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(stat.folderName), \(stat.totalChangedLines) changed lines, +\(stat.additions) additions, -\(stat.deletions) deletions, \(stat.touchedFilesCount) files"
        )
    }

    // MARK: - Working Tree Changes

    private var workingTreeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Observed \(Self.timeFormatter.string(from: snapshot.workingTree.observedAt))")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                Spacer()
                if !snapshot.workingTree.isClean {
                    Text("\(snapshot.workingTree.pendingPathsCount) pending path\(snapshot.workingTree.pendingPathsCount == 1 ? "" : "s")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.primaryInk)
                }
            }

            if snapshot.workingTree.isClean {
                Label("Working tree clean — no uncommitted changes", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(GitLoomTheme.mint)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(GitLoomTheme.mint.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(GitLoomTheme.mint.opacity(0.35), lineWidth: 1)
                    )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(snapshot.workingTree.entries) { entry in
                            workingTreeRow(entry)
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 260)
            }
        }
    }

    private func workingTreeRow(_ entry: WorkingTreeEntry) -> some View {
        let displayPath = entry.originalPath.map { "\($0) → \(entry.path)" } ?? entry.path

        return HStack(spacing: 8) {
            Text(displayPath)
                .font(.caption.monospaced())
                .foregroundStyle(GitLoomTheme.primaryInk)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            if entry.isConflicted {
                statusBadge("Conflicted", tint: GitLoomTheme.coral)
            }
            if entry.isStaged {
                statusBadge("Staged", tint: GitLoomTheme.mint)
            }
            if entry.isUnstaged {
                statusBadge("Unstaged", tint: GitLoomTheme.amber)
            }
            if entry.isUntracked {
                statusBadge("Untracked", tint: GitLoomTheme.sky)
            }

            if entry.isBinary {
                Text("Binary")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.amber)
            } else if entry.additions != nil || entry.deletions != nil {
                HStack(spacing: 4) {
                    Text("+\(entry.additions ?? 0)")
                        .foregroundStyle(GitLoomTheme.mint)
                    Text("-\(entry.deletions ?? 0)")
                        .foregroundStyle(GitLoomTheme.coral)
                }
                .font(.caption2.monospacedDigit())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(GitLoomTheme.canvas.opacity(0.5))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(workingTreeAccessibilityLabel(entry, displayPath: displayPath))
    }

    private func statusBadge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
    }

    private func workingTreeAccessibilityLabel(_ entry: WorkingTreeEntry, displayPath: String) -> String {
        var statuses: [String] = []
        if entry.isConflicted { statuses.append("Conflicted") }
        if entry.isStaged { statuses.append("Staged") }
        if entry.isUnstaged { statuses.append("Unstaged") }
        if entry.isUntracked { statuses.append("Untracked") }
        let statusText = statuses.isEmpty ? "Modified" : statuses.joined(separator: ", ")
        if entry.isBinary {
            return "\(displayPath), \(statusText), Binary"
        }
        return "\(displayPath), \(statusText)"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()
}
