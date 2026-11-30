import SwiftUI
import GitLoomCore

/// Top workspace bar with repository identity, worktree/shallow badges, period controls,
/// manual refresh, and PDF export trigger.
public struct RepositoryHeaderView: View {
    @Bindable var store: WorkspaceStore
    let isCompact: Bool
    let onOpenRepository: () -> Void

    @State private var selectedPreset: PeriodPreset = .sevenDays
    @State private var customStartDate: Date = Date()
    @State private var customEndDate: Date = Date()

    public init(
        store: WorkspaceStore,
        isCompact: Bool,
        onOpenRepository: @escaping () -> Void
    ) {
        self.store = store
        self.isCompact = isCompact
        self.onOpenRepository = onOpenRepository
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isCompact {
                VStack(alignment: .leading, spacing: 10) {
                    identityCluster
                    controlsCluster
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    identityCluster
                    Spacer(minLength: 8)
                    controlsCluster
                }
            }

            if selectedPreset == .custom {
                customDateBar
            }
        }
        .gitLoomCard(cornerRadius: 12, padding: 12)
        .onAppear {
            syncPeriodControls(from: store.period)
        }
        .onChange(of: store.period) { _, newValue in
            syncPeriodControls(from: newValue)
        }
    }

    private var identityCluster: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Open Repository…", action: onOpenRepository)
                if !store.recentRepositories.isEmpty {
                    Menu("Recent Repositories") {
                        ForEach(store.recentRepositories, id: \.self) { path in
                            Button(URL(fileURLWithPath: path).lastPathComponent + " — " + path) {
                                Task { await store.openRepository(at: URL(fileURLWithPath: path)) }
                            }
                        }
                    }
                }
                Divider()
                Button("Close Repository") {
                    store.closeRepository()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(GitLoomTheme.mint)
                    Text(store.snapshot?.repository.displayName ?? store.activeRepository?.displayName ?? "Repository")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.primaryInk)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(GitLoomTheme.surfaceElevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(GitLoomTheme.elevatedBorder, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Switch or open repository")

            if let repo = store.snapshot?.repository ?? store.activeRepository {
                if repo.isLinkedWorktree {
                    headerBadge("Linked Worktree", systemImage: "folder.badge.gearshape", tint: GitLoomTheme.sky)
                }
                if repo.isShallowRepository {
                    headerBadge("Shallow Clone", systemImage: "scissors", tint: GitLoomTheme.amber)
                }
            }

            if let head = store.snapshot?.head {
                Text(head.summaryLabel)
                    .font(.caption.monospaced())
                    .foregroundStyle(GitLoomTheme.mutedSage)
                    .lineLimit(1)
            }
        }
    }

    private var controlsCluster: some View {
        Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        presetPicker
                        Text(store.period.formattedRangeLabel)
                            .font(.caption)
                            .foregroundStyle(GitLoomTheme.mutedSage)
                            .lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        refreshButton
                        exportButton
                    }
                }
            } else {
                HStack(spacing: 10) {
                    presetPicker

                    Text(store.period.formattedRangeLabel)
                        .font(.caption)
                        .foregroundStyle(GitLoomTheme.mutedSage)
                        .lineLimit(1)

                    refreshButton
                    exportButton
                }
            }
        }
    }

    private var presetPicker: some View {
        Picker("Reporting period", selection: $selectedPreset) {
            ForEach(PeriodPreset.allCases) { preset in
                Text(preset.rawValue).tag(preset)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 280)
        .onChange(of: selectedPreset) { oldPreset, newPreset in
            guard oldPreset != newPreset, newPreset != store.period.preset else { return }
            Task { await store.selectPreset(newPreset) }
        }
        .accessibilityLabel("Reporting period preset")
    }

    private var refreshButton: some View {
        Button {
            Task { await store.refreshNow() }
        } label: {
            HStack(spacing: 5) {
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                Text("Refresh")
            }
        }
        .buttonStyle(.bordered)
        .tint(GitLoomTheme.mint)
        .disabled(store.isRefreshing || store.activeRepository == nil)
        .accessibilityLabel("Refresh repository")
    }

    private var exportButton: some View {
        Button {
            store.openExportSheet()
        } label: {
            Label("Export PDF…", systemImage: "doc.richtext")
        }
        .buttonStyle(.borderedProminent)
        .tint(GitLoomTheme.mint)
        .foregroundStyle(GitLoomTheme.canvas)
        .disabled(store.snapshot == nil)
        .accessibilityLabel("Export PDF report")
    }

    private var customDateBar: some View {
        HStack(spacing: 12) {
            DatePicker(
                "From",
                selection: $customStartDate,
                displayedComponents: .date
            )
            .datePickerStyle(.compact)
            .onChange(of: customStartDate) { _, newStart in
                Task { await store.updateCustomPeriod(startDate: newStart, endDate: customEndDate) }
            }

            DatePicker(
                "To",
                selection: $customEndDate,
                displayedComponents: .date
            )
            .datePickerStyle(.compact)
            .onChange(of: customEndDate) { _, newEnd in
                Task { await store.updateCustomPeriod(startDate: customStartDate, endDate: newEnd) }
            }

            Text("Time zone: \(store.period.timeZone.identifier)")
                .font(.caption)
                .foregroundStyle(GitLoomTheme.mutedSage)

            Spacer()
        }
        .foregroundStyle(GitLoomTheme.primaryInk)
        .padding(.top, 4)
    }

    private func headerBadge(_ title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.14))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tint.opacity(0.45), lineWidth: 1)
            )
    }

    private func syncPeriodControls(from period: ReportingPeriod) {
        selectedPreset = period.preset
        customStartDate = period.startInstant
        customEndDate = period.endDayStart
    }
}
