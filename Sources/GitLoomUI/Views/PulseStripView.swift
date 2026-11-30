import SwiftUI
import GitLoomCore

/// Four-card Repository Pulse summary strip highlighting commits, branch tips,
/// pending working-tree paths, and local upstream tracking status.
public struct PulseStripView: View {
    public let snapshot: RepositorySnapshot
    public let isCompact: Bool

    public init(snapshot: RepositorySnapshot, isCompact: Bool) {
        self.snapshot = snapshot
        self.isCompact = isCompact
    }

    private var columns: [GridItem] {
        let count = isCompact ? 2 : 4
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    public var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            metricCard(
                title: "Commits in range",
                value: "\(snapshot.commitsInRangeCount)",
                subtitle: "\(snapshot.mergesInRangeCount) merge\(snapshot.mergesInRangeCount == 1 ? "" : "s") · \(snapshot.period.formattedRangeLabel)",
                accent: GitLoomTheme.mint,
                systemImage: "point.3.connected.trianglepath.dotted"
            )

            metricCard(
                title: LayoutMetrics.localBranchTipsCardTitle,
                value: "\(snapshot.localBranchTipsInRangeCount)",
                subtitle: "\(snapshot.localBranchTips.count) local branch\(snapshot.localBranchTips.count == 1 ? "" : "es") in repository",
                accent: GitLoomTheme.amber,
                systemImage: "arrow.branch"
            )

            metricCard(
                title: "Pending paths",
                value: "\(snapshot.workingTree.pendingPathsCount)",
                subtitle: workingTreeSubtitle,
                accent: snapshot.workingTree.isClean ? GitLoomTheme.sage : GitLoomTheme.coral,
                systemImage: snapshot.workingTree.isClean ? "checkmark.circle" : "doc.badge.ellipsis"
            )

            metricCard(
                title: "Upstream",
                value: snapshot.upstreamStatus.displayTitle,
                subtitle: "\(snapshot.upstreamStatus.detailSubtitle) · Locally observed",
                accent: GitLoomTheme.lilac,
                systemImage: "arrow.up.arrow.down.circle"
            )
        }
    }

    private var workingTreeSubtitle: String {
        let timeText = Self.timeFormatter.string(from: snapshot.workingTree.observedAt)
        if snapshot.workingTree.isClean {
            return "Clean at \(timeText)"
        }
        return "Observed \(timeText) · +\(snapshot.workingTree.totalAdditions) / -\(snapshot.workingTree.totalDeletions)"
    }

    private func metricCard(
        title: String,
        value: String,
        subtitle: String,
        accent: Color,
        systemImage: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .lineLimit(1)
            }

            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(GitLoomTheme.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(GitLoomTheme.mutedSage)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .gitLoomCard(cornerRadius: 12, padding: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value), \(subtitle)")
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()
}
