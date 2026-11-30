import Foundation
import Observation
import GitLoomCore

/// Immutable snapshot frozen at the moment the user opens the Report Export sheet (`GL-07`).
public struct ExportSheetState: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let frozenSnapshot: RepositorySnapshot
    public let frozenGraphNodes: [GraphNodeLayout]
    public let frozenSelectedCommitOID: String?
    public let frozenSelectedCommitDiff: CommitDiffSummary?
    public var options: ReportVisibilityOptions

    public init(
        id: UUID = UUID(),
        frozenSnapshot: RepositorySnapshot,
        frozenGraphNodes: [GraphNodeLayout],
        frozenSelectedCommitOID: String?,
        frozenSelectedCommitDiff: CommitDiffSummary?,
        options: ReportVisibilityOptions = ReportVisibilityOptions()
    ) {
        self.id = id
        self.frozenSnapshot = frozenSnapshot
        self.frozenGraphNodes = frozenGraphNodes
        self.frozenSelectedCommitOID = frozenSelectedCommitOID
        self.frozenSelectedCommitDiff = frozenSelectedCommitDiff
        self.options = options
    }
}

struct GraphRevealRequest: Hashable {
    let oid: String
    let id = UUID()
}

/// Main-actor workspace state coordinator managing repository lifecycle, generation-stamped
/// refresh safety (`GL-05`), selection retention, pagination, and frozen PDF export (`GL-07`).
@MainActor
@Observable
public final class WorkspaceStore {
    // MARK: - Dependencies

    public let gitReader: any GitReading
    public let monitor: any RepositoryMonitoring
    public let layoutEngine: any GraphLayoutComputing
    public let reportService: (any ReportPDFProviding)?

    private let recentPathsDefaults: UserDefaults
    private let recentPathsKey: String
    private let nowProvider: @Sendable () -> Date

    // MARK: - Observable State

    public private(set) var activeRepository: RepositoryIdentity?
    public private(set) var snapshot: RepositorySnapshot?
    public private(set) var graphPage: GraphLayoutPage?
    private(set) var graphRevealRequest: GraphRevealRequest?
    public private(set) var visibleCommitLimit: Int = 100
    public private(set) var selectedCommitOID: String?
    public private(set) var selectedCommitDiff: CommitDiffSummary?
    public private(set) var selectedCommitDiffError: String?
    /// An explicitly assigned interval stays fixed even if it carries a preset label.
    public var period: ReportingPeriod {
        get { currentPeriod }
        set {
            currentPeriod = newValue
            rollsPeriodOnRefresh = false
        }
    }
    private var currentPeriod: ReportingPeriod
    private var rollsPeriodOnRefresh = true
    public private(set) var isRefreshing: Bool = false
    public private(set) var isStaleSnapshot: Bool = false
    public private(set) var lastError: RepositoryOpenError?
    public private(set) var staleRefreshWarning: String?
    public private(set) var newlyArrivedCommitOIDs: Set<String> = []
    public var activeExportDraft: ExportSheetState?
    public private(set) var recentRepositories: [String] = []

    // MARK: - Generation & Session Coordination

    private var currentSessionID: UUID = UUID()
    private var nextGeneration: UInt64 = 0
    private var latestAppliedGeneration: UInt64 = 0
    private var knownSessionCommitOIDs: Set<String> = []
    private let taskBox = TaskCancellationBox()

    public init(
        gitReader: any GitReading,
        monitor: any RepositoryMonitoring,
        layoutEngine: any GraphLayoutComputing = GraphLayoutEngine(),
        reportService: (any ReportPDFProviding)? = nil,
        recentPathsDefaults: UserDefaults = .standard,
        recentPathsKey: String = "GitLoom.recentRepositoryPaths",
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.gitReader = gitReader
        self.monitor = monitor
        self.layoutEngine = layoutEngine
        self.reportService = reportService
        self.recentPathsDefaults = recentPathsDefaults
        self.recentPathsKey = recentPathsKey
        self.nowProvider = nowProvider
        self.currentPeriod = ReportingPeriod.trailing(
            days: 7,
            endingOn: nowProvider(),
            timeZone: .current,
            preset: .sevenDays
        )
        self.recentRepositories = recentPathsDefaults.stringArray(forKey: recentPathsKey) ?? []
    }

    deinit {
        taskBox.cancelAll()
    }

    // MARK: - Repository Lifecycle

    public func openRepository(at url: URL) async {
        cancelBackgroundWork()

        let sessionID = UUID()
        currentSessionID = sessionID
        nextGeneration = 0
        latestAppliedGeneration = 0
        knownSessionCommitOIDs = []

        activeRepository = nil
        snapshot = nil
        graphPage = nil
        graphRevealRequest = nil
        visibleCommitLimit = 100
        selectedCommitOID = nil
        selectedCommitDiff = nil
        selectedCommitDiffError = nil
        isRefreshing = true
        isStaleSnapshot = false
        lastError = nil
        staleRefreshWarning = nil
        newlyArrivedCommitOIDs = []

        do {
            let repo = try await gitReader.resolveRepository(at: url)
            guard sessionID == currentSessionID, !Task.isCancelled else { return }

            activeRepository = repo
            recordRecentRepository(path: repo.workingTreePath)
            startMonitoring(repository: repo, sessionID: sessionID)
            await performRefresh(for: repo, sessionID: sessionID)
        } catch {
            guard sessionID == currentSessionID, !Task.isCancelled else { return }
            isRefreshing = false
            lastError = Self.mapOpenError(error, fallbackPath: url.path)
        }
    }

    public func closeRepository() {
        cancelBackgroundWork()
        currentSessionID = UUID()
        nextGeneration = 0
        latestAppliedGeneration = 0
        knownSessionCommitOIDs = []

        activeRepository = nil
        snapshot = nil
        graphPage = nil
        graphRevealRequest = nil
        visibleCommitLimit = 100
        selectedCommitOID = nil
        selectedCommitDiff = nil
        selectedCommitDiffError = nil
        isRefreshing = false
        isStaleSnapshot = false
        lastError = nil
        staleRefreshWarning = nil
        newlyArrivedCommitOIDs = []
    }

    public func removeRecentRepository(_ path: String) {
        recentRepositories.removeAll { $0 == path }
        recentPathsDefaults.set(recentRepositories, forKey: recentPathsKey)
    }

    // MARK: - Refresh & Period Controls

    public func refreshNow() async {
        guard let repo = activeRepository else { return }
        let sessionID = currentSessionID
        await performRefresh(for: repo, sessionID: sessionID)
    }

    public func selectPreset(_ preset: PeriodPreset) async {
        if let rollingPeriod = rollingPeriod(for: preset) {
            currentPeriod = rollingPeriod
            rollsPeriodOnRefresh = true
        } else {
            period = ReportingPeriod(
                startYear: period.startYear,
                startMonth: period.startMonth,
                startDay: period.startDay,
                endYear: period.endYear,
                endMonth: period.endMonth,
                endDay: period.endDay,
                timeZone: period.timeZone,
                preset: .custom
            )
        }
        if activeRepository != nil {
            await refreshNow()
        }
    }

    public func updateCustomPeriod(startDate: Date, endDate: Date) async {
        period = ReportingPeriod.custom(from: startDate, to: endDate, timeZone: period.timeZone)
        if activeRepository != nil {
            await refreshNow()
        }
    }

    public func updatePeriod(_ newPeriod: ReportingPeriod) async {
        period = newPeriod
        if activeRepository != nil {
            await refreshNow()
        }
    }

    public func jumpToLatestActivity() async {
        guard let latestDate = snapshot?.latestCommitDate else { return }
        period = ReportingPeriod.trailing(
            days: 7,
            endingOn: latestDate,
            timeZone: period.timeZone,
            preset: .custom
        )
        if activeRepository != nil {
            await refreshNow()
        }
    }

    // MARK: - Pagination & Commit Selection

    public func loadMoreCommits() {
        visibleCommitLimit += 100
        relayoutVisibleCommits()
    }

    /// Expands the branch map to include a result selected from the complete timeline.
    func revealCommit(_ oid: String) {
        if let index = snapshot?.commits.firstIndex(where: { $0.oid == oid }), index >= visibleCommitLimit {
            visibleCommitLimit = (index / 100 + 1) * 100
            relayoutVisibleCommits()
        }
        selectCommit(oid)
        graphRevealRequest = GraphRevealRequest(oid: oid)
    }

    private func relayoutVisibleCommits() {
        guard let snapshot else { return }
        graphPage = layoutEngine.layout(
            commits: snapshot.commits,
            head: snapshot.head,
            pageIndex: 0,
            pageSize: visibleCommitLimit
        )
    }

    public func selectCommit(_ oid: String?) {
        taskBox.setDiffTask(nil)
        selectedCommitDiff = nil
        selectedCommitDiffError = nil
        selectedCommitOID = oid

        guard let oid, let snapshot else { return }

        if let cached = snapshot.commitDiffs[oid], cached.commitOID == oid {
            selectedCommitDiff = cached
            return
        }

        guard let commit = snapshot.commits.first(where: { $0.oid == oid }),
              let repo = activeRepository else { return }

        let sessionID = currentSessionID
        let generation = snapshot.generation
        let task = Task { [weak self] in
            guard let self else { return }
            let result: Result<CommitDiffSummary, Error>
            do {
                result = .success(try await self.gitReader.diffSummary(for: commit, in: repo))
            } catch {
                result = .failure(error)
            }
            guard
                  !Task.isCancelled,
                  self.currentSessionID == sessionID,
                  self.snapshot?.generation == generation,
                  self.selectedCommitOID == oid else { return }
            switch result {
            case .success(let diff) where diff.commitOID == oid:
                self.selectedCommitDiff = diff
            case .success:
                self.selectedCommitDiffError = "Git returned file details for a different commit."
            case .failure(let error):
                self.selectedCommitDiffError = error.localizedDescription
            }
        }
        taskBox.setDiffTask(task)
    }

    public func selectNextCommit() {
        let commits = visibleCommits
        guard !commits.isEmpty else { return }
        guard let currentOID = selectedCommitOID,
              let index = commits.firstIndex(where: { $0.oid == currentOID }) else {
            selectCommit(commits.first?.oid)
            return
        }
        let nextIndex = min(commits.count - 1, index + 1)
        selectCommit(commits[nextIndex].oid)
    }

    public func selectPreviousCommit() {
        let commits = visibleCommits
        guard !commits.isEmpty else { return }
        guard let currentOID = selectedCommitOID,
              let index = commits.firstIndex(where: { $0.oid == currentOID }) else {
            selectCommit(commits.first?.oid)
            return
        }
        let prevIndex = max(0, index - 1)
        selectCommit(commits[prevIndex].oid)
    }

    public func selectHeadCommit() {
        guard let snapshot else { return }
        if let headOID = snapshot.head.currentOID,
           snapshot.commits.contains(where: { $0.oid == headOID }) {
            selectCommit(headOID)
        } else {
            selectCommit(snapshot.commits.first?.oid)
        }
    }

    public func clearNewlyArrivedCommits() {
        newlyArrivedCommitOIDs.removeAll()
    }

    // MARK: - Frozen Export Preview (GL-07)

    public func openExportSheet() {
        guard let snapshot else { return }

        var enrichedCommitDiffs = snapshot.commitDiffs.filter { $0.key == $0.value.commitOID }
        if let selectedCommitOID,
           let selectedCommitDiff,
           selectedCommitDiff.commitOID == selectedCommitOID {
            enrichedCommitDiffs[selectedCommitOID] = selectedCommitDiff
        }

        let frozenSnapshot = RepositorySnapshot(
            sessionID: snapshot.sessionID,
            generation: snapshot.generation,
            capturedAt: snapshot.capturedAt,
            repository: snapshot.repository,
            period: snapshot.period,
            head: snapshot.head,
            upstreamStatus: snapshot.upstreamStatus,
            localBranchTips: snapshot.localBranchTips,
            localBranchTipsInRangeCount: snapshot.localBranchTipsInRangeCount,
            tags: snapshot.tags,
            commits: snapshot.commits,
            commitsInRangeCount: snapshot.commitsInRangeCount,
            mergesInRangeCount: snapshot.mergesInRangeCount,
            folderActivity: snapshot.folderActivity,
            totalFolderAdditions: snapshot.totalFolderAdditions,
            totalFolderDeletions: snapshot.totalFolderDeletions,
            totalFolderChangedLines: snapshot.totalFolderChangedLines,
            folderActivityCoverage: snapshot.folderActivityCoverage,
            workingTree: snapshot.workingTree,
            commitDiffs: enrichedCommitDiffs,
            unavailableNotices: snapshot.unavailableNotices
        )

        let fullGraphPage = layoutEngine.layout(
            commits: frozenSnapshot.commits,
            head: frozenSnapshot.head,
            pageIndex: 0,
            pageSize: max(1, frozenSnapshot.commits.count)
        )

        activeExportDraft = ExportSheetState(
            id: UUID(),
            frozenSnapshot: frozenSnapshot,
            frozenGraphNodes: fullGraphPage.nodes,
            frozenSelectedCommitOID: selectedCommitOID,
            frozenSelectedCommitDiff: selectedCommitOID.flatMap { enrichedCommitDiffs[$0] },
            options: ReportVisibilityOptions()
        )
    }

    public func closeExportSheet() {
        activeExportDraft = nil
    }

    func saveExportPDF(_ data: Data, draftID: UUID, to destination: URL) throws {
        guard activeExportDraft?.id == draftID, let reportService else { return }
        try reportService.exportPDF(data, to: destination)
        closeExportSheet()
    }

    public func buildExportPayload(for draft: ExportSheetState) -> ImmutableReportPayload? {
        guard let reportService else { return nil }
        return reportService.buildPayload(
            from: draft.frozenSnapshot,
            graphNodes: draft.frozenGraphNodes,
            selectedCommitOID: draft.frozenSelectedCommitOID,
            options: draft.options
        )
    }

    public func renderExportPDFData(for draft: ExportSheetState) throws -> Data? {
        guard let reportService, let payload = buildExportPayload(for: draft) else { return nil }
        return try reportService.renderPDF(from: payload)
    }

    // MARK: - Private Helpers

    private var visibleCommits: [CommitRecord] {
        graphPage?.nodes.map(\.commit) ?? snapshot?.commits ?? []
    }

    private func cancelBackgroundWork() {
        taskBox.cancelAll()
    }

    private func rollingPeriod(for preset: PeriodPreset) -> ReportingPeriod? {
        guard let days = preset.dayCount else { return nil }
        return ReportingPeriod.trailing(
            days: days,
            endingOn: nowProvider(),
            timeZone: period.timeZone,
            preset: preset
        )
    }

    private func startMonitoring(repository: RepositoryIdentity, sessionID: UUID) {
        let stream = monitor.observeChanges(for: repository)
        let task = Task { [weak self] in
            for await _ in stream {
                guard !Task.isCancelled else { break }
                guard let self, self.currentSessionID == sessionID else { break }
                await self.refreshNow()
            }
        }
        taskBox.setMonitorTask(task)
    }

    private func performRefresh(for repo: RepositoryIdentity, sessionID: UUID) async {
        nextGeneration &+= 1
        let generation = nextGeneration
        if rollsPeriodOnRefresh,
           let rollingPeriod = rollingPeriod(for: period.preset),
           rollingPeriod != period {
            currentPeriod = rollingPeriod
        }
        let activePeriod = period
        let activeSelection = selectedCommitOID
        isRefreshing = true

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let newSnapshot = try await self.gitReader.buildSnapshot(
                    for: repo,
                    sessionID: sessionID,
                    generation: generation,
                    period: activePeriod,
                    selectedCommitOID: activeSelection,
                    maxFullStatCommits: nil
                )
                guard !Task.isCancelled,
                      self.currentSessionID == sessionID,
                      newSnapshot.sessionID == sessionID,
                      newSnapshot.generation >= self.latestAppliedGeneration else {
                    return
                }
                self.applySnapshot(newSnapshot)
            } catch is CancellationError {
                if self.currentSessionID == sessionID, self.nextGeneration == generation {
                    self.isRefreshing = false
                }
            } catch {
                guard !Task.isCancelled,
                      self.currentSessionID == sessionID,
                      generation >= self.latestAppliedGeneration else {
                    return
                }
                self.isRefreshing = false
                if self.snapshot != nil {
                    self.isStaleSnapshot = true
                    self.staleRefreshWarning = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                } else {
                    self.lastError = Self.mapOpenError(error, fallbackPath: repo.workingTreePath)
                }
            }
        }

        taskBox.setRefreshTask(task)
        await task.value
    }

    private func applySnapshot(_ newSnapshot: RepositorySnapshot) {
        latestAppliedGeneration = newSnapshot.generation
        isRefreshing = false
        isStaleSnapshot = false
        staleRefreshWarning = nil
        lastError = nil

        let currentOIDs = Set(newSnapshot.commits.map(\.oid))
        if !knownSessionCommitOIDs.isEmpty {
            let arrived = currentOIDs.subtracting(knownSessionCommitOIDs)
            if !arrived.isEmpty {
                newlyArrivedCommitOIDs.formUnion(arrived)
            }
        }
        knownSessionCommitOIDs.formUnion(currentOIDs)

        let retainedSelection: String?
        if let currentSelection = selectedCommitOID,
           newSnapshot.commits.contains(where: { $0.oid == currentSelection }) {
            retainedSelection = currentSelection
        } else if let headOID = newSnapshot.head.currentOID,
                  newSnapshot.commits.contains(where: { $0.oid == headOID }) {
            retainedSelection = headOID
        } else {
            retainedSelection = newSnapshot.commits.first?.oid
        }

        snapshot = newSnapshot
        graphPage = layoutEngine.layout(
            commits: newSnapshot.commits,
            head: newSnapshot.head,
            pageIndex: 0,
            pageSize: visibleCommitLimit
        )
        selectCommit(retainedSelection)
    }

    private func recordRecentRepository(path: String) {
        var updated = recentRepositories.filter { $0 != path }
        updated.insert(path, at: 0)
        if updated.count > 10 {
            updated = Array(updated.prefix(10))
        }
        recentRepositories = updated
        recentPathsDefaults.set(updated, forKey: recentPathsKey)
    }

    private static func mapOpenError(_ error: Error, fallbackPath: String) -> RepositoryOpenError {
        if let openError = error as? RepositoryOpenError {
            return openError
        }
        return .corruptedRepository(details: "\(fallbackPath): \(error.localizedDescription)")
    }
}

private final class TaskCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var monitorTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?

    func setMonitorTask(_ task: Task<Void, Never>?) {
        lock.withLock {
            monitorTask?.cancel()
            monitorTask = task
        }
    }

    func setRefreshTask(_ task: Task<Void, Never>?) {
        lock.withLock {
            refreshTask?.cancel()
            refreshTask = task
        }
    }

    func setDiffTask(_ task: Task<Void, Never>?) {
        lock.withLock {
            diffTask?.cancel()
            diffTask = task
        }
    }

    func cancelAll() {
        lock.withLock {
            monitorTask?.cancel()
            monitorTask = nil
            refreshTask?.cancel()
            refreshTask = nil
            diffTask?.cancel()
            diffTask = nil
        }
    }
}
