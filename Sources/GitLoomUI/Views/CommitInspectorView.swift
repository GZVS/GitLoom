import AppKit
import SwiftUI
import GitLoomCore

/// Inspector panel displaying the selected commit's metadata, explicit comparison basis,
/// and changed file statistics.
public struct CommitInspectorView: View {
    public let commit: CommitRecord?
    public let diff: CommitDiffSummary?

    @State private var didCopyOID: Bool = false

    public init(commit: CommitRecord?, diff: CommitDiffSummary?) {
        self.commit = commit
        self.diff = diff
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Commit Inspector", systemImage: "doc.text.magnifyingglass")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.primaryInk)
                Spacer()
                if let diff {
                    HStack(spacing: 8) {
                        Text("+\(diff.totalAdditions)")
                            .foregroundStyle(GitLoomTheme.mint)
                        Text("-\(diff.totalDeletions)")
                            .foregroundStyle(GitLoomTheme.coral)
                        if diff.binaryFilesCount > 0 {
                            Text("\(diff.binaryFilesCount) binary")
                                .foregroundStyle(GitLoomTheme.amber)
                        }
                    }
                    .font(.caption.monospacedDigit().weight(.semibold))
                }
            }

            if let commit {
                commitHeader(commit)
                comparisonBanner(commit: commit, diff: diff)
                changedFilesList(commit: commit, diff: diff)
            } else {
                emptyPrompt
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .gitLoomCard(cornerRadius: 12, padding: 14)
    }

    private func commitHeader(_ commit: CommitRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(commit.subject)
                .font(.title3.weight(.semibold))
                .foregroundStyle(GitLoomTheme.primaryInk)
                .textSelection(.enabled)

            if !commit.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(commit.body.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.callout)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .textSelection(.enabled)
                    .padding(.vertical, 2)
            }

            HStack(spacing: 10) {
                Label("\(commit.authorName) <\(commit.authorEmail)>", systemImage: "person")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .lineLimit(1)

                Spacer()

                Text(Self.dateFormatter.string(from: commit.committerDate))
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }

            HStack(spacing: 8) {
                Text("Commit \(commit.shortOID)")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(GitLoomTheme.mint)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(commit.oid, forType: .string)
                    didCopyOID = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        didCopyOID = false
                    }
                } label: {
                    Label(didCopyOID ? "Copied full OID" : "Copy full OID", systemImage: didCopyOID ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(GitLoomTheme.mint)
                .accessibilityLabel("Copy full commit object ID \(commit.oid)")

                Text(commit.oid)
                    .font(.caption2.monospaced())
                    .foregroundStyle(GitLoomTheme.mutedSage.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    @ViewBuilder
    private func comparisonBanner(commit: CommitRecord, diff: CommitDiffSummary?) -> some View {
        let basisText: String = {
            if let diff {
                return diff.comparison.descriptionLabel
            }
            if commit.isShallowBoundary, let missing = commit.unavailableShallowParentOIDs.first {
                return ComparisonBasis.unavailableShallowParent(oid: missing).descriptionLabel
            }
            if commit.isMerge, let firstParent = commit.parentOIDs.first {
                return ComparisonBasis.firstParentOfMerge(oid: firstParent, totalParents: commit.parentOIDs.count).descriptionLabel
            }
            if let firstParent = commit.parentOIDs.first {
                return ComparisonBasis.parent(oid: firstParent).descriptionLabel
            }
            return ComparisonBasis.rootEmptyTree.descriptionLabel
        }()

        Label(basisText, systemImage: "arrow.left.arrow.right")
            .font(.caption)
            .foregroundStyle(GitLoomTheme.amber)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(GitLoomTheme.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(GitLoomTheme.elevatedBorder, lineWidth: 1)
            )
    }

    @ViewBuilder
    private func changedFilesList(commit: CommitRecord, diff: CommitDiffSummary?) -> some View {
        if let diff {
            if case .unavailableShallowParent = diff.comparison {
                Text("File diff is unavailable because this commit's parent is outside the shallow clone boundary.")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.coral)
                    .padding(.vertical, 8)
            } else if diff.files.isEmpty {
                Text("No file differences recorded for this comparison.")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(diff.files) { file in
                            fileStatRow(file)
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 260)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading diff for \(commit.shortOID)…")
                    .font(.caption)
                    .foregroundStyle(GitLoomTheme.mutedSage)
            }
            .padding(.vertical, 10)
        }
    }

    private func fileStatRow(_ file: ChangedFileStat) -> some View {
        let displayPath = file.previousPath.map { "\($0) → \(file.path)" } ?? file.path

        return HStack(spacing: 8) {
            changeKindBadge(file.changeKind)

            Text(displayPath)
                .font(.caption.monospaced())
                .foregroundStyle(GitLoomTheme.primaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 8)

            if file.isBinary {
                Text("Binary")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GitLoomTheme.amber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(GitLoomTheme.amber.opacity(0.14)))
            } else {
                HStack(spacing: 6) {
                    Text("+\(file.additions ?? 0)")
                        .foregroundStyle(GitLoomTheme.mint)
                    Text("-\(file.deletions ?? 0)")
                        .foregroundStyle(GitLoomTheme.coral)
                }
                .font(.caption.monospacedDigit())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(GitLoomTheme.canvas.opacity(0.5))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(fileAccessibilityLabel(file, displayPath: displayPath))
    }

    private func changeKindBadge(_ kind: FileChangeKind) -> some View {
        let (letter, tint): (String, Color) = switch kind {
        case .added: ("A", GitLoomTheme.mint)
        case .modified: ("M", GitLoomTheme.amber)
        case .deleted: ("D", GitLoomTheme.coral)
        case .renamed: ("R", GitLoomTheme.lilac)
        case .copied: ("C", GitLoomTheme.sky)
        case .typeChanged: ("T", GitLoomTheme.sage)
        case .unmerged: ("U", GitLoomTheme.coral)
        }

        return Text(letter)
            .font(.caption2.monospaced().weight(.bold))
            .foregroundStyle(tint)
            .frame(width: 18, height: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.16)))
    }

    private func fileAccessibilityLabel(_ file: ChangedFileStat, displayPath: String) -> String {
        if file.isBinary {
            return "\(file.changeKind.rawValue) \(displayPath), Binary"
        }
        return "\(file.changeKind.rawValue) \(displayPath), +\(file.additions ?? 0) additions, -\(file.deletions ?? 0) deletions"
    }

    private var emptyPrompt: some View {
        Text("Select a commit in the Branch Map to inspect its message, comparison basis, and changed files.")
            .font(.callout)
            .foregroundStyle(GitLoomTheme.mutedSage)
            .padding(.vertical, 20)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
